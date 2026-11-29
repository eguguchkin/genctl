# shellcheck shell=bash
# ── container: the image pin, run arguments, weight download, podman wrappers ─
# Facts (thenoise docker/): the entrypoint CMD=serve (it sets --host 0.0.0.0
# itself, but we pass it explicitly); download — --entrypoint
# /opt/thenoise/bin/python3 …/scripts/download.py --out /models/<dir>; the
# cache volume is mandatory (without it a recompile takes minutes); devices
# + KFD_GID + seccomp=unconfined + ipc=host.

GENCTL_IMAGE="${GENCTL_IMAGE:-ghcr.io/lemonade-sdk/thenoise:0.17.0-gfx1151}" # fix:pin — SPEC I4, an upgrade = an explicit bump
CACHE_VOLUME=genctl-cache                                                    # named volume (MIOpen/Triton/Inductor)
CONTAINER_PORT=8000                                                          # the port INSIDE the container

# Purpose: the GID of the /dev/kfd owner (for --group-add in rootFUL podman/docker).
#
# Limitations/assumptions: GENCTL_KFD_GID — an env hook for faux tests (the
#   test container has no /dev/kfd); in prod always stat. In rootLESS podman
#   a numeric gid does not work (EXP-001 fact: the node in userns = nogroup,
#   EACCES) — there gpu_group_args gives keep-groups.
#
# @stdout string     # GID
# @returns integer   # no /dev/kfd → 1
kfd_gid() {
  [ -n "${GENCTL_KFD_GID:-}" ] && {
    echo "$GENCTL_KFD_GID"
    return 0
  }
  stat -c %g /dev/kfd 2>/dev/null
}

# Purpose: the group arguments for GPU access — rootless podman needs
#   keep-groups (the user's host groups are carried into the container as
#   is), rootful podman/docker — the numeric gid of the node owner (the
#   thenoise docs/docker.md pattern). Tests: a faux podman in PATH or the
#   GENCTL_ROOTLESS hook.
#
# @stdout string     # "--group-add …"
# @returns never
gpu_group_args() {
  local rootless="${GENCTL_ROOTLESS:-$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null)}"
  if [ "$rootless" = "true" ]; then
    echo "--group-add keep-groups"
  else
    echo "--group-add $(kfd_gid)"
  fi
}

# Purpose: clean serve arguments: @MODELS@ → /models + host/port/cache.
#   A pure function (tests): string work only.
#
# @param 1: string    # the profile's GENCTL_SERVE_ARGS
# @stdout string     # the ready serve-command tail
# @returns integer
render_serve_args() {
  local s="${1//@MODELS@//models}"
  printf '%s --host 0.0.0.0 --port %s --cache-dir /cache\n' "$s" "$CONTAINER_PORT"
}

# Purpose: the full podman run argument list for the server. A pure function
#   (tests): the group arrives ready (gpu_group_args), no machine calls.
#
# @param 1: string    # profile id (the genctl-<id> container name)
# @param 2: string    # host port
# @param 3: string    # host bind
# @param 4: string    # the profile's serve arguments (with @MODELS@)
# @param 5: string    # group arguments (gpu_group_args output)
# @stdout string     # podman run … <image> serve … arguments
# @returns integer
container_run_args() {
  local id="$1" port="$2" bind="$3" serve group="${5:-}"
  serve=$(render_serve_args "$4")
  printf '%s\n' "-d --name genctl-$id --init --restart no
    --device /dev/kfd --device /dev/dri
    $group
    --security-opt seccomp=unconfined --ipc=host
    -v $MODELS_DIR:/models
    -v $CACHE_VOLUME:/cache
    -v $OUTPUT_DIR:/output
    -v $CORE_DIR/tpl/python/logsite:/opt/logsite:ro
    -e PYTHONPATH=/opt/logsite -e GENCTL_LOG_LEVEL=${GENCTL_LOG_LEVEL:-INFO}
    -p $bind:$port:$CONTAINER_PORT
    $GENCTL_IMAGE serve $serve"
}

# Purpose: prepare an env file with HF_TOKEN for the download container.
#   huggingface_hub 1.x does NOT read the legacy ~/.cache/huggingface/token
#   (EXP-003 fact: GatedRepoError with the file mounted) — the working
#   channel: the HF_TOKEN variable via podman --env-file (the value never
#   lands in argv/ps).
#
# @stdout string     # the env-file path ('' = no token); cleanup — hf_env_cleanup
# @returns integer
hf_env_prepare() {
  [ -s "$HF_TOKEN_FILE" ] || {
    echo ""
    return 0
  }
  local f
  f=$(mktemp)
  chmod 600 "$f"
  printf 'HF_TOKEN=%s\n' "$(cat "$HF_TOKEN_FILE")" >"$f"
  echo "$f"
}

# Purpose: remove the env file made by hf_env_prepare.
#
# @param 1: string
# @returns integer
hf_env_cleanup() {
  [ -n "${1:-}" ] && rm -f "$1"
  return 0
}

# Purpose: the weight download command (no GPU devices — like thenoise's
#   compose download service). A profile may set GENCTL_DOWNLOAD_CMD —
#   a full override for models outside download.py (flux3); macros:
#   @MODELS@ → the host weights dir, @ENVFILE@ → the --env-file with
#   HF_TOKEN, @SCRIPT@ → mounts core/tpl/hf-fetch.py.
#   A pure function (tests).
#
# @param 1: string    # GENCTL_DOWNLOAD_ARGS
# @param 2: string    # GENCTL_MODEL_DIR (the --out tail)
# @stdout string
# @returns integer
download_cmd() {
  local env_args=""
  [ -s "$HF_TOKEN_FILE" ] && env_args="--env-file ${GENCTL_HF_ENV_FILE:-__unset__}"
  if [ -n "${GENCTL_DOWNLOAD_CMD:-}" ]; then
    local s="${GENCTL_DOWNLOAD_CMD//@MODELS@/$MODELS_DIR}"
    s="${s//@ENVFILE@/$env_args}"
    printf '%s\n' "${s//@SCRIPT@/-v $CORE_DIR/tpl/hf-fetch.py:/opt/hf-fetch.py:ro}"
    return 0
  fi
  printf '%s\n' "--rm --entrypoint /opt/thenoise/bin/python3
    $env_args -v $MODELS_DIR:/models
    $GENCTL_IMAGE /opt/thenoise/scripts/download.py $1 --out /models/$2"
}

# Purpose: does the container exist (any state).
c_exists() { podman container exists "$1" 2>/dev/null; }

# Purpose: the container state: running|exited|missing.
#
# @param 1: string    # container name
# @stdout string
# @returns integer   # always 0
c_state() {
  if ! c_exists "$1"; then
    echo missing
    return 0
  fi
  if podman ps --format '{{.Names}}' 2>/dev/null | grep -qxF "$1"; then
    echo running
  else
    echo exited
  fi
}
