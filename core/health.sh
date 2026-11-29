# shellcheck shell=bash
# ── health/smoke: готовность thenoise и проверка «реально рисует» ────────────
# Факты (thenoise docs/api.md): GET /health — модель загружена (до тех пор
# порт молчит: loading крупной модели = минуты, их healthcheck start_period
# 15 мин); POST /text2image — синхронный PNG.

HEALTH_TIMEOUT="${GENCTL_HEALTH_TIMEOUT:-1200}" # SPEC §7: потолок 20 мин
HEALTH_STEP=10

# Purpose: чистый парсер /health → поля для status/watch. Схема — ФАКТ
#   EXP-001: {"status":"ok","models":["anima"],"medium":"image",
#   "capabilities":{...,"image":{"t2i":true,"i2i":false},...}}.
#   «edit» = capabilities.image.i2i. Тесты: fixture-строки.
#
# @param 1: string    # тело /health (JSON)
# @stdout string     # «model=NAME editing=true|false» ('' если поля нет)
# @returns integer   # всегда 0
parse_health() {
  local models editing
  models=$(printf '%s' "$1" | grep -o '"models"[[:space:]]*:[[:space:]]*\[[^]]*\]' | head -n1 | sed -n 's/.*\["\([^"]*\)".*/\1/p')
  editing=$(printf '%s' "$1" | grep -o '"i2i"[[:space:]]*:[[:space:]]*[a-z]*' | head -n1 | grep -oE '[a-z0-9]+$')
  printf 'model=%s editing=%s\n' "${models:-}" "${editing:-}"
}

# Purpose: статус job'а из тела GET /jobs/{id} (api.md: queued|running|
#   completed|failed|canceled). Тесты: fixture-строки.
#
# @param 1: string
# @stdout string     # статус ('' = не распознано)
# @returns integer   # всегда 0
parse_job_status() {
  printf '%s' "$1" | grep -o '"status"[[:space:]]*:[[:space:]]*"[a-z]*' | head -n1 | grep -oE '[a-z]+$'
  return 0
}

# Purpose: прогресс job'а одной строкой («sampling 6/8»). Тесты: fixtures.
#
# @param 1: string
# @stdout string
# @returns integer   # всегда 0
parse_job_progress() {
  local st sp of
  st=$(printf '%s' "$1" | grep -o '"stage"[[:space:]]*:[[:space:]]*"[a-z_]*"' | head -n1 | sed -n 's/.*"\([a-z_]*\)"$/\1/p')
  sp=$(printf '%s' "$1" | grep -o '"step"[[:space:]]*:[[:space:]]*[0-9]*' | head -n1 | grep -oE '[0-9]+$')
  of=$(printf '%s' "$1" | grep -o '"of"[[:space:]]*:[[:space:]]*[0-9]*' | head -n1 | grep -oE '[0-9]+$')
  printf '%s %s/%s\n' "${st:-—}" "${sp:--}" "${of:--}"
  return 0
}

# Purpose: подождать готовности /health с прогресс-строкой; таймаут = die с
#   диагностикой из логов (SPEC: таймаут — ошибка с рецептом, не тишина).
#
# @param 1: string    # имя контейнера (для диагностики)
# @param 2: string    # хост-порт
# @returns never      # таймаут/не 200 → die rc 1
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

# Purpose: smoke — маленькая генерация через живой сервер; гейт включения
#   юнитов (SPEC §7). PNG-магию проверяем по байтам ответа.
#
# @param 1: string    # хост-порт
# @stdout string     # «SMOKE: OK»
# @returns never     # не PNG (image) / не glb (mesh) / не mp4 (video) → die rc 1
smoke() {
  local port="$1" f
  f=$(mktemp)
  if [ "${GENCTL_MEDIUM:-image}" = "mesh" ]; then
    # mesh-медиум: POST /mesh (sync) с репозиторной картинкой; шагов 4 —
    # смоук должен быть быстрым (дефолт модели 30). Ответ .glb → магия «glTF».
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
    # видео: POST /video (sync), T2V без картинки; кадры/шаги/размер —
    # профильные минимумы лестницы кодека (быстрый смоук). Ответ mp4 → «ftyp».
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
