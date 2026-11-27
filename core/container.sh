# shellcheck shell=bash
# ── контейнер: образ-пин, аргументы run, download весов, обёртки podman ──────
# Факты (thenoise docker/): entrypoint CMD=serve (—host 0.0.0.0 ставит сам,
# но мы передаём явно); download — --entrypoint /opt/thenoise/bin/python3
# …/scripts/download.py --out /models/<dir>; кэш-волюм обязателен (без него
# recompile минутами); устройства + KFD_GID + seccomp=unconfined + ipc=host.

GENCTL_IMAGE="${GENCTL_IMAGE:-ghcr.io/lemonade-sdk/thenoise:0.17.0-gfx1151}" # fix:pin — SPEC И4, апгрейд = явный bump
CACHE_VOLUME=genctl-cache                                                    # named volume (MIOpen/Triton/Inductor)
CONTAINER_PORT=8000                                                          # порт ВНУТРИ контейнера

# Purpose: GID владельца /dev/kfd (для --group-add в rootFUL podman/docker).
#
# Limitations/assumptions: GENCTL_KFD_GID — env-крюк faux-тестов (в
#   тест-контейнере /dev/kfd нет); в проде всегда stat. В rootLESS podman
#   числовой gid не работает (факт EXP-001: узел в userns = nogroup, EACCES)
#   — там gpu_group_args даёт keep-groups.
#
# @stdout string     # GID
# @returns integer   # нет /dev/kfd → 1
kfd_gid() {
  [ -n "${GENCTL_KFD_GID:-}" ] && {
    echo "$GENCTL_KFD_GID"
    return 0
  }
  stat -c %g /dev/kfd 2>/dev/null
}

# Purpose: аргументы группы для GPU-доступа — rootless podman требует
#   keep-groups (хост-группы юзера переносятся в контейнер как есть),
#   rootful podman/docker — числовой gid владельца узла (паттерн thenoise
#   docs/docker.md). Тесты: faux podman в PATH или GENCTL_ROOTLESS-крюк.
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

# Purpose: чистые serve-аргументы: @MODELS@ → /models + хост/порт/кэш.
#   Чистая функция (тесты): только строковая работа.
#
# @param 1: string    # GENCTL_SERVE_ARGS профиля
# @stdout string     # готовый хвост команды serve
# @returns integer
render_serve_args() {
  local s="${1//@MODELS@//models}"
  printf '%s --host 0.0.0.0 --port %s --cache-dir /cache\n' "$s" "$CONTAINER_PORT"
}

# Purpose: полный аргументный список podman run для сервера. Чистая функция
#   (тесты): группа приходит готовой (gpu_group_args), без вызовов машины.
#
# @param 1: string    # id профиля (имя контейнера genctl-<id>)
# @param 2: string    # хост-порт
# @param 3: string    # хост-bind
# @param 4: string    # serve-аргументы профиля (с @MODELS@)
# @param 5: string    # group-аргументы (выход gpu_group_args)
# @stdout string     # аргументы podman run … <image> serve …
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

# Purpose: подготовить env-файл с HF_TOKEN для download-контейнера.
#   huggingface_hub 1.x НЕ читает legacy ~/.cache/huggingface/token
#   (факт EXP-003: GatedRepoError при смонтированном файле) — рабочий
#   канал: переменная HF_TOKEN через podman --env-file (значение не
#   попадает в argv/ps).
#
# @stdout string     # путь к env-файлу ('' = токена нет); cleanup — hf_env_cleanup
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

# Purpose: убрать env-файл из hf_env_prepare.
#
# @param 1: string
# @returns integer
hf_env_cleanup() {
  [ -n "${1:-}" ] && rm -f "$1"
  return 0
}

# Purpose: команда download весов (без GPU-устройств — как compose-сервис
#   download у thenoise). Профиль может задать GENCTL_DOWNLOAD_CMD —
#   полный override для моделей вне download.py (flux3); макросы:
#   @MODELS@ → хост-каталог весов, @ENVFILE@ → --env-file с HF_TOKEN,
#   @SCRIPT@ → маунт core/tpl/hf-fetch.py.
#   Чистая функция (тесты).
#
# @param 1: string    # GENCTL_DOWNLOAD_ARGS
# @param 2: string    # GENCTL_MODEL_DIR (хвост --out)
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

# Purpose: есть ли контейнер (любого состояния).
c_exists() { podman container exists "$1" 2>/dev/null; }

# Purpose: состояние контейнера: running|exited|missing.
#
# @param 1: string    # имя контейнера
# @stdout string
# @returns integer   # всегда 0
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
