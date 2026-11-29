# shellcheck shell=bash
# ── health/smoke: thenoise readiness and a "it really draws" check ──────────
# Facts (thenoise docs/api.md): GET /health — the model is loaded (until
# then the port is silent: loading a large model = minutes, their
# healthcheck start_period is 15 min); POST /text2image — a synchronous PNG.

HEALTH_TIMEOUT="${GENCTL_HEALTH_TIMEOUT:-1200}" # SPEC §7: the 20-min ceiling
HEALTH_STEP=10

# Purpose: a clean /health parser → fields for status/watch. The schema is a FACT
#   the live schema: {"status":"ok","models":["anima"],"medium":"image",
#   "capabilities":{...,"image":{"t2i":true,"i2i":false},...}}.
#   "edit" = capabilities.image.i2i. Tests: fixture lines.
#
# @param 1: string    # the /health body (JSON)
# @stdout string     # "model=NAME editing=true|false" ('' if the field is absent)
# @returns integer   # always 0
parse_health() {
  local models editing
  models=$(printf '%s' "$1" | grep -o '"models"[[:space:]]*:[[:space:]]*\[[^]]*\]' | head -n1 | sed -n 's/.*\["\([^"]*\)".*/\1/p')
  editing=$(printf '%s' "$1" | grep -o '"i2i"[[:space:]]*:[[:space:]]*[a-z]*' | head -n1 | grep -oE '[a-z0-9]+$')
  printf 'model=%s editing=%s\n' "${models:-}" "${editing:-}"
}

# Purpose: can the live model edit? Pure gate over a /health body: i2i=false
#   (a definite gen-only model) → rc 1; true or unrecognized (degraded/old
#   schema) → rc 0 — the server stays the judge when we cannot tell.
#
# @param 1: string    # /health body (JSON)
# @returns integer  # 0 = edit allowed
edit_capable() {
  [ "$(parse_health "$1" | grep -o 'editing=[a-z]*' | cut -d= -f2)" = false ] && return 1
  return 0
}

# Purpose: a job's status from the GET /jobs/{id} body (api.md: queued|running|
#   completed|failed|canceled). Tests: fixture lines.
#
# @param 1: string
# @stdout string     # the status ('' = unrecognized)
# @returns integer   # always 0
parse_job_status() {
  printf '%s' "$1" | grep -o '"status"[[:space:]]*:[[:space:]]*"[a-z]*' | head -n1 | grep -oE '[a-z]+$'
  return 0
}

# Purpose: a job's progress in one line ("sampling 6/8"). Tests: fixtures.
#
# @param 1: string
# @stdout string
# @returns integer   # always 0
parse_job_progress() {
  local st sp of
  st=$(printf '%s' "$1" | grep -o '"stage"[[:space:]]*:[[:space:]]*"[a-z_]*"' | head -n1 | sed -n 's/.*"\([a-z_]*\)"$/\1/p')
  sp=$(printf '%s' "$1" | grep -o '"step"[[:space:]]*:[[:space:]]*[0-9]*' | head -n1 | grep -oE '[0-9]+$')
  of=$(printf '%s' "$1" | grep -o '"of"[[:space:]]*:[[:space:]]*[0-9]*' | head -n1 | grep -oE '[0-9]+$')
  printf '%s %s/%s\n' "${st:-—}" "${sp:--}" "${of:--}"
  return 0
}

# Purpose: wait for /health readiness with a progress line; timeout = die
#   with log-based diagnostics (SPEC: a timeout is an error with a recipe,
#   not silence).
#
# @param 1: string    # container name (for diagnostics)
# @param 2: string    # host port
# @returns never      # timeout/not 200 → die rc 1
wait_health() {
  local name="$1" port="$2" waited=0 body
  log "Waiting for /health (model load takes minutes; ceiling ${HEALTH_TIMEOUT}s)"
  while [ "$waited" -lt "$HEALTH_TIMEOUT" ]; do
    if body=$(curl -fsS --max-time 5 "http://127.0.0.1:$port/health" 2>/dev/null); then
      printf '%s\n' "$(parse_health "$body")"
      return 0
    fi
    sleep "$HEALTH_STEP"
    waited=$((waited + HEALTH_STEP))
    printf '\r  waiting… %ds' "$waited"
  done
  printf '\n' || true
  die "health did not answer within ${HEALTH_TIMEOUT}s — see logs: genctl logs -n 100 (container $name)"
}

# Purpose: smoke — a small generation through the live server; the gate for
#   enabling the units (SPEC §7). The PNG magic is checked on the response bytes.
#
# @param 1: string    # host port
# @stdout string     # «SMOKE: OK»
# @returns never     # not a PNG (image) / not a glb (mesh) / not an mp4 (video) → die rc 1
smoke() {
  local port="$1" f
  f=$(mktemp)
  if [ "${GENCTL_MEDIUM:-image}" = "mesh" ]; then
    # mesh medium: POST /mesh (sync) with a repo image; 4 steps — the smoke
    # must be fast (the model default is 30). The response .glb → the "glTF" magic.
    local b64
    b64=$(base64 -w0 "$CORE_DIR/tpl/smoke_mesh.png")
    if ! curl -fsS --max-time "${GENCTL_SMOKE_TIMEOUT:-300}" \
      -H 'content-type: application/json' \
      -d "{\"image\":\"$b64\",\"steps\":4,\"output_format\":\"glb\"}" \
      "http://127.0.0.1:$port/mesh" -o "$f"; then
      rm -f "$f"
      die "smoke: /mesh failed to answer (rc != 0) — genctl logs -n 50"
    fi
    if [ "$(head -c4 "$f" | od -An -tx1 | tr -d ' \n')" != 676c5446 ]; then
      head -c 300 "$f" >&2 || true
      rm -f "$f"
      die "smoke: /mesh response is not a glb (no glTF magic) — genctl logs -n 50"
    fi
  elif [ "${GENCTL_MEDIUM:-image}" = "video" ]; then
    # video: POST /video (sync), T2V without an image; frames/steps/size — the
    # profile's codec-ladder minimums (a fast smoke). The response mp4 → "ftyp".
    local w h
    w=${GENCTL_SMOKE_SIZE%%x*}
    h=${GENCTL_SMOKE_SIZE#*x}
    if ! curl -fsS --max-time "${GENCTL_SMOKE_TIMEOUT:-300}" \
      -H 'content-type: application/json' \
      -d "{\"prompt\":\"genctl smoke test, a red square\",\"width\":$w,\"height\":$h,\"frames\":${GENCTL_SMOKE_FRAMES:-9},\"fps\":24,\"steps\":${GENCTL_SMOKE_STEPS:-4},\"guidance_scale\":${GENCTL_SMOKE_GUIDANCE:-1},\"output_format\":\"mp4\"}" \
      "http://127.0.0.1:$port/video" -o "$f"; then
      rm -f "$f"
      die "smoke: /video failed to answer (rc != 0) — genctl logs -n 50"
    fi
    if [ "$(tail -c +5 "$f" | head -c 4 | od -An -tx1 | tr -d ' \n')" != 66747970 ]; then
      head -c 300 "$f" >&2 || true
      rm -f "$f"
      die "smoke: /video response is not an mp4 (no ftyp magic) — genctl logs -n 50"
    fi
  else
    if ! curl -fsS --max-time "${GENCTL_SMOKE_TIMEOUT:-300}" \
      -H 'content-type: application/json' \
      -d '{"prompt":"genctl smoke test, a red square","width":512,"height":512}' \
      "http://127.0.0.1:$port/text2image" -o "$f"; then
      rm -f "$f"
      die "smoke: /text2image failed to answer (rc != 0) — genctl logs -n 50"
    fi
    if [ "$(head -c4 "$f" | od -An -tx1 | tr -d ' \n')" != 89504e47 ]; then
      head -c 300 "$f" >&2 || true
      rm -f "$f"
      die "smoke: /text2image response is not a PNG — genctl logs -n 50"
    fi
  fi
  rm -f "$f"
  echo "SMOKE: OK"
}
