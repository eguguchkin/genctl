# shellcheck shell=bash
# ── команды: start/stop/status/pull/logs/watch/gen/ui/doctor/uninstall ───────
# Контракты — SPEC §6. Смена профиля = явный stop + start (автомата нет).

# Purpose: cmd start <профиль> [флаги] — полный цикл (SPEC §6): preflight →
#   RAM-гейт → pull весов → контейнер → health → smoke → юниты → канон.
#   Повторный start при живом контейнере — отказ (явность, смена профиля
#   через stop+start).
#
# @param 1: string     # id профиля
# @flags --port N --bind A --no-autostart --yes
# @returns never
cmd_start() {
  local usage="использование: genctl start <профиль> [--port N] [--bind A] [--no-autostart] [--yes] [--hf-token T]"
  local profile="" port="${GENCTL_PORT_DEFAULT}" bind="${GENCTL_BIND_DEFAULT}" no_autostart=0 hf_token_arg=""
  while [ $# -gt 0 ]; do
    case "$1" in
    --port)
      [ $# -ge 2 ] || die "$usage"
      port="$2"
      isint "$port" || die "start: --port не число: $port"
      shift 2
      ;;
    --bind)
      [ $# -ge 2 ] || die "$usage"
      bind="$2"
      shift 2
      ;;
    --no-autostart)
      no_autostart=1
      shift
      ;;
    --yes)
      # shellcheck disable=SC2034  # читает ask() из common.sh
      ASSUME_YES=1
      shift
      ;;
    --hf-token)
      [ $# -ge 2 ] || die "$usage"
      hf_token_arg="$2"
      shift 2
      ;;
    --hf-token=*)
      hf_token_arg="${1#*=}"
      shift
      ;;
    -*) die "start: неизвестный флаг '$1' — $usage" ;;
    *)
      [ -z "$profile" ] || die "$usage"
      profile="$1"
      shift
      ;;
    esac
  done
  [ -n "$profile" ] || die "$usage"
  profile_load "$profile"
  [ -n "$hf_token_arg" ] && hf_token_set "$hf_token_arg"
  hf_token_ensure

  local container="genctl-$GENCTL_PROFILE_ID"
  preflight_deps
  preflight_gpu
  preflight_port "$bind" "$port"
  ram_gate_check "$GENCTL_RAM_GATE_GIB"
  if [ "$(c_state "$container")" = running ]; then
    die "$container уже запущен — смена профиля: genctl stop && genctl start <другой>"
  fi

  # веса: главный файл отсутствует → докачиваем через контейнер (без GPU)
  if ! weights_present "$GENCTL_CHECK_FILE"; then
    log "Весов нет — качаю ~${GENCTL_MODEL_GB} GB в $MODELS_DIR (контейнер download)"
    mkdir -p "$MODELS_DIR"
    GENCTL_HF_ENV_FILE=$(hf_env_prepare)
    # shellcheck disable=SC2086,SC2046  # сплит по пробелам — намеренный (аргументы run)
    podman run $(download_cmd "$GENCTL_DOWNLOAD_ARGS" "$GENCTL_MODEL_DIR") ||
      {
        hf_env_cleanup "${GENCTL_HF_ENV_FILE:-}"
        die "скачивание не удалось${GENCTL_HF_GATED:+ (gated: 401/403 = токен протух или лицензия не принята — обнови: genctl pull $GENCTL_PROFILE_ID --hf-token=hf_новый, или rm $HF_TOKEN_FILE — спросит скрыто)} — повтори: genctl pull $GENCTL_PROFILE_ID"
      }
    hf_env_cleanup "${GENCTL_HF_ENV_FILE:-}"
  else
    echo "веса на месте: $(host_check_file "$GENCTL_CHECK_FILE")"
  fi

  podman image exists "$GENCTL_IMAGE" || podman pull "$GENCTL_IMAGE" || {
    die "образ $GENCTL_IMAGE не выкачался — проверь сеть/тег"
  }

  # маунт-источники обязаны существовать ДО run (rootless podman не создаёт их
  # сам; факт EXP-001: «statfs .data/output» → контейнер не создался)
  mkdir -p "$MODELS_DIR" "$OUTPUT_DIR" "$LOG_DIR"

  # упавший/exited контейнер с тем же именем блокирует run — честный recreate
  # (факт EXP-001; «running» отсечён выше)
  c_exists "$container" && podman rm -f "$container" >/dev/null

  log "Запускаю $container (порт $bind:$port)"
  local run_args group_args
  group_args=$(gpu_group_args) # rootless → keep-groups (факт EXP-001: числовой gid в userns не матчится)
  run_args=$(container_run_args "$GENCTL_PROFILE_ID" "$port" "$bind" "$GENCTL_SERVE_ARGS" "$group_args")
  # shellcheck disable=SC2086
  podman run $run_args || die "контейнер не создался — genctl logs"

  canon_write "$GENCTL_PROFILE_ID" "$port" "$bind" "$container"
  local health
  health=$(wait_health "$container" "$port") # die при таймауте
  echo "$health"
  smoke "$port"

  if [ "$no_autostart" = 1 ]; then
    echo "автозапуск не включён (--no-autostart)"
  else
    units_install "$GENCTL_PROFILE_ID" "$container"
    echo "автозапуск: genctl-watchdog.timer включён (явный stop его гасит)"
  fi
  marker_remove

  echo
  log "Готово: $GENCTL_PROFILE_DESC"
  echo "  API:  http://localhost:$port/health"
  echo "  UI:   http://localhost:$port/"
  echo "  генерация: genctl gen \"prompt\"; остановка: genctl stop"
}

# Purpose: cmd stop — честный стоп активного стека (SPEC §6): podman stop,
#   юниты вниз, маркер явного stop. Ничего активно — «не запущено», rc 0.
#
# @returns integer
cmd_stop() {
  local container
  container=$(canon_get GENCTL_CONTAINER)
  if [ -z "$container" ] || [ "$(c_state "$container")" = missing ]; then
    echo "не запущено"
    return 0
  fi
  log "Останавливаю $container"
  podman stop -t 60 "$container" >/dev/null || warn "podman stop вернул ошибку (контейнер уже мёртв?)"
  units_remove
  marker_touch
  echo "остановлен; автозапуск погашен маркером — start снимет его"
  return 0
}

# Purpose: чистая сводка /jobs для status/watch — счётчики по статусам +
#   последний job. Тесты: fixture-строка.
#
# @param 1: string    # тело GET /jobs (JSON-массив)
# @stdout string     # «queued=N running=N completed=N last=ID:STATUS:stage/step/of»
# @returns integer
parse_jobs_summary() {
  local q r c last
  q=$(printf '%s' "$1" | grep -o '"status"[[:space:]]*:[[:space:]]*"queued"' | wc -l)
  r=$(printf '%s' "$1" | grep -o '"status"[[:space:]]*:[[:space:]]*"running"' | wc -l)
  c=$(printf '%s' "$1" | grep -o '"status"[[:space:]]*:[[:space:]]*"completed"' | wc -l)
  last=$(printf '%s' "$1" | python3 -c '
import json,sys
try: jobs=json.load(sys.stdin)
except Exception: print("-"); raise SystemExit
if not jobs: print("-"); raise SystemExit
j=jobs[-1]; p=j.get("progress") or {}
print(str(j.get("id","?"))+":"+str(j.get("status","?"))+":"+str(p.get("stage","-"))+"/"+str(p.get("step","-"))+"/"+str(p.get("of","-")))
' 2>/dev/null) || last="-"
  printf 'queued=%s running=%s completed=%s last=%s\n' "$q" "$r" "$c" "$last"
}

# Purpose: cmd status [--json] — жив? профиль? /health, очередь.
#
# @flags --json
# @returns integer
# Purpose: cmd profiles — список профилей: id, объём весов, RAM-гейт,
#   описание. Источник — profiles/*.sh; битый профиль не валит список
#   (строка с пометкой), подробно — genctl pull <id>. Чистая функция.
#
# @returns integer
cmd_profiles() {
  local id f
  printf '%-14s %8s  %-11s  %s\n' "ПРОФИЛЬ" "ВЕСА" "RAM-ГЕЙТ" "ОПИСАНИЕ"
  for f in "$PROFILES_DIR"/*.sh; do
    [ -e "$f" ] || continue
    id=$(basename "$f" .sh)
    (
      # shellcheck disable=SC1090
      source "$f" 2>/dev/null || exit 1
      [ "${GENCTL_PROFILE_ID:-}" = "$id" ] || exit 1
      printf '%-14s %4s GB  гейт %2s GiB  %s\n' \
        "$id" "${GENCTL_MODEL_GB:-?}" "${GENCTL_RAM_GATE_GIB:-?}" \
        "${GENCTL_PROFILE_DESC:-?}"
    ) || printf '%-14s  (битый профиль — подробности: genctl pull %s)\n' "$id" "$id"
  done
}

cmd_status() {
  local json=0
  [ "${1:-}" = "--json" ] || { [ $# -eq 0 ] || die "использование: genctl status [--json]"; }
  [ "${1:-}" = "--json" ] && json=1
  local profile
  profile=$(canon_get GENCTL_PROFILE)
  local port
  port=$(canon_get GENCTL_PORT)
  [ -n "$port" ] || port="$GENCTL_PORT_DEFAULT"
  local container
  container=$(canon_get GENCTL_CONTAINER)
  [ -n "$container" ] || die "стек ни разу не запускался — genctl start <профиль>"
  local state
  state=$(c_state "$container")
  local health=""
  jobs=""
  if [ "$state" = running ]; then
    health=$(curl -fsS --max-time 3 "http://127.0.0.1:$port/health" 2>/dev/null || echo "")
    jobs=$(curl -fsS --max-time 3 "http://127.0.0.1:$port/jobs" 2>/dev/null || echo "")
  fi
  if [ "$json" = 1 ]; then
    printf '{"profile":"%s","port":"%s","container":"%s","state":"%s","model":"%s","jobs":{%s}}\n' \
      "$profile" "$port" "$container" "$state" \
      "$(parse_health "$health" | sed 's/model=//; s/ editing=.*//')" \
      "$(printf '%s' "$jobs" | grep -o '"status"[[:space:]]*:[[:space:]]*"[a-z]*"' | sed 's/.*: *//' | sort | uniq -c | awk '{printf "\"%s\":%s,", $2, $1}' | sed 's/,$//')"
    return 0
  fi
  echo "профиль:   ${profile:-—}   порт: $port   контейнер: $container ($state)"
  [ -n "$health" ] && echo "health:    $(parse_health "$health")"
  [ -n "$jobs" ] && echo "очередь:   $(parse_jobs_summary "$jobs")"
  return 0
}

# Purpose: записать/перезаписать токен в $HF_TOKEN_FILE (600, umask-путь).
#   Единая точка записи: --hf-token у start/pull и скрытый ввод
#   hf_token_ensure. Значение в argv попадает только при явном --hf-token
#   (однопользовательская машина; для скрытого ввода — rm файла и повтор).
#
# Side effects: writes/overwrites $HF_TOKEN_FILE.
#
# @param 1: string  # токен
# @returns never   # пустой токен → die rc 1
hf_token_set() {
  [ -n "$1" ] || die "пустой токен — создай read-токен: https://huggingface.co/settings/tokens"
  mkdir -p "$(dirname "$HF_TOKEN_FILE")"
  (
    umask 077
    printf '%s\n' "$1" >"$HF_TOKEN_FILE"
  )
  chmod 600 "$HF_TOKEN_FILE"
  echo "токен сохранён: $HF_TOKEN_FILE"
}

# Purpose: гейт gated-весов (профиль ставит GENCTL_HF_GATED=1): токена
#   $HF_TOKEN_FILE нет → спросить скрытым вводом (TTY) с сохранением 600,
#   либо — не TTY (скрипты/CI) — die с полным рецептом. Сам токен в argv/ps
#   не попадает (в контейнер идёт через --env-file, hf_env_prepare).
#
# @returns never    # нет токена и не TTY / пустой ввод → die rc 1
hf_token_ensure() {
  [ "${GENCTL_HF_GATED:-}" = 1 ] || return 0
  [ -s "$HF_TOKEN_FILE" ] && return 0
  if [ -t 0 ]; then
    printf 'Профилю %s нужен HF-токен: репо gated, лицензию модели прими на её странице hf.co.\nТокен (read; ввод скрыт): ' "$GENCTL_PROFILE_ID"
    local tok
    IFS= read -rs tok
    printf '\n'
    hf_token_set "$tok"
  else
    die "профилю '$GENCTL_PROFILE_ID' нужен HF-токен (gated-репо). Создай read-токен: https://huggingface.co/settings/tokens, прими лицензию на странице модели и запиши его: umask 077; printf '%s\\n' hf_… > $HF_TOKEN_FILE; chmod 600 $HF_TOKEN_FILE — затем повтори команду"
  fi
}

# Purpose: cmd pull <профиль> — prefetch весов без старта (idempotent: HF
#   hub сам пропускает уже скачанное).
#
# @param 1: string
# @returns never
cmd_pull() {
  local usage='использование: genctl pull <профиль> [--hf-token T]'
  local profile="" hf_token_arg=""
  while [ $# -gt 0 ]; do
    case "$1" in
    --hf-token)
      [ $# -ge 2 ] || die "$usage"
      hf_token_arg="$2"
      shift 2
      ;;
    --hf-token=*)
      hf_token_arg="${1#*=}"
      shift
      ;;
    -*) die "pull: неизвестный флаг '$1' — $usage" ;;
    *)
      [ -z "$profile" ] || die "$usage"
      profile="$1"
      shift
      ;;
    esac
  done
  [ -n "$profile" ] || die "$usage"
  profile_load "$profile"
  [ -n "$hf_token_arg" ] && hf_token_set "$hf_token_arg"
  hf_token_ensure
  preflight_deps
  mkdir -p "$MODELS_DIR"
  log "Качаю ~${GENCTL_MODEL_GB} GB: $GENCTL_PROFILE_DESC"
  GENCTL_HF_ENV_FILE=$(hf_env_prepare)
  # shellcheck disable=SC2086,SC2046
  podman run $(download_cmd "$GENCTL_DOWNLOAD_ARGS" "$GENCTL_MODEL_DIR") ||
    {
      hf_env_cleanup "${GENCTL_HF_ENV_FILE:-}"
      die "скачивание не удалось${GENCTL_HF_GATED:+ (gated: 401/403 = токен протух или лицензия не принята — обнови: genctl pull $GENCTL_PROFILE_ID --hf-token=hf_новый, или rm $HF_TOKEN_FILE — спросит скрыто)} — повтори: genctl pull $GENCTL_PROFILE_ID"
    }
  hf_env_cleanup "${GENCTL_HF_ENV_FILE:-}"
  echo "готово: $(host_check_file "$GENCTL_CHECK_FILE")"
}

# Purpose: cmd logs [-f] [-n N] — логи контейнера активного стека.
cmd_logs() {
  local container
  container=$(canon_get GENCTL_CONTAINER)
  [ -n "$container" ] || die "стек ни разу не запускался — genctl start <профиль>"
  # shellcheck disable=SC2086
  podman logs "$@" "$container"
}

# Purpose: гейт медиума для gen/edit — они говорят только с image-профилем.
#   Активный mesh-профиль → честный отказ с рецептом (до health-проверки,
#   до curl). Нет канона — не мешаем: своё «сервер не жив» ниже.
#
# @param 1: string   # имя команды для текста ошибки (gen|edit)
# @returns never    # mesh-профиль → die rc 1
require_medium_image() {
  local active
  active=$(canon_get GENCTL_PROFILE)
  [ -n "$active" ] || return 0
  profile_load "$active"
  if [ "$GENCTL_MEDIUM" != "image" ]; then
    local alt="genctl start <профиль>"
    case "$GENCTL_MEDIUM" in
    mesh) alt="genctl mesh <картинка>" ;;
    video) alt='genctl video "промпт"' ;;
    esac
    die "$1: активный профиль '$active' — медиум '$GENCTL_MEDIUM', картинки он не строит. Для него: $alt; для картинок: genctl stop && genctl start <профиль> (список: genctl profiles)"
  fi
}

# Purpose: cmd gen "prompt" [флаги] — одна картинка через ЖИВОЙ сервер
#   (SPEC §6: сервер не поднимаем; отказ с рецептом).
#
# @param 1: string    # prompt
# @flags --profile P --out F --steps N --seed N --size WxH
# @returns never
cmd_gen() {
  local usage='использование: genctl gen "prompt" [--profile P] [--out F] [--steps N] [--seed N] [--size WxH]'
  local prompt="" want_profile="" out="" steps="" seed="" size=""
  while [ $# -gt 0 ]; do
    case "$1" in
    --profile)
      [ $# -ge 2 ] || die "$usage"
      want_profile="$2"
      shift 2
      ;;
    --out)
      [ $# -ge 2 ] || die "$usage"
      out="$2"
      shift 2
      ;;
    --steps)
      [ $# -ge 2 ] || die "$usage"
      steps="$2"
      isint "$steps" || die "gen: --steps не число"
      shift 2
      ;;
    --seed)
      [ $# -ge 2 ] || die "$usage"
      seed="$2"
      isint "$seed" || die "gen: --seed не число"
      shift 2
      ;;
    --size)
      [ $# -ge 2 ] || die "$usage"
      size="$2"
      shift 2
      ;;
    -*) die "gen: неизвестный флаг '$1' — $usage" ;;
    *)
      [ -z "$prompt" ] || die "$usage"
      prompt="$1"
      shift
      ;;
    esac
  done
  [ -n "$prompt" ] || die "$usage"
  local active
  active=$(canon_get GENCTL_PROFILE)
  if [ -n "$want_profile" ] && [ "$want_profile" != "$active" ]; then
    die "сервер поднят с профилем '${active:-—}', а просят '$want_profile' — genctl stop && genctl start $want_profile"
  fi
  require_medium_image gen
  local port
  port=$(canon_get GENCTL_PORT)
  [ -n "$port" ] || port="$GENCTL_PORT_DEFAULT"
  if ! curl -fsS --max-time 3 "http://127.0.0.1:$port/health" >/dev/null 2>&1; then
    die "сервер не жив — подними явно: genctl start ${active:-<профиль>} (подъём = минуты компиляции, поэтому только явно)"
  fi

  local body
  body="{\"prompt\":\"$(json_escape "$prompt")\""
  [ -n "$steps" ] && body="$body,\"steps\":$steps"
  [ -n "$seed" ] && body="$body,\"seed\":$seed"
  if [ -n "$size" ]; then
    local w="${size%x*}" h="${size#*x}"
    if ! isint "$w" || ! isint "$h"; then
      die "gen: --size ждёт WxH, например 1024x1024 (получено '$size')"
    fi
    body="$body,\"width\":$w,\"height\":$h"
  fi
  body="$body}"

  # очередь /jobs (SPEC §8): прогресс виден в watch, resolved-seed в job'е,
  # длительность попадает в метрики скорости панели
  [ -n "$out" ] || out="$OUTPUT_DIR/gen-$(ts).png"
  local seed_out
  seed_out=$(job_submit_fetch "$port" "/jobs/text2image" "$body" "$out") ||
    return 1 # die внутри — рецепт уже напечатан
  echo "готово: $out ($(du -h "$out" | cut -f1))  $seed_out"
}

# Purpose: cmd edit <картинка> "инструкция" [флаги] — редактирование через
#   живой сервер (очередь /jobs/edit; image = base64 сырых байтов, api.md).
#   Размер вывода задаёт первая картинка (флаги размера нет).
#
# @param 1: string    # путь к исходной картинке
# @param 2: string    # инструкция
# @flags --profile P --out F --steps N --seed N
# @returns never
cmd_edit() {
  local usage='использование: genctl edit <картинка> "инструкция" [--profile P] [--out F] [--steps N] [--seed N]'
  local image="" prompt="" want_profile="" out="" steps="" seed=""
  while [ $# -gt 0 ]; do
    case "$1" in
    --profile)
      [ $# -ge 2 ] || die "$usage"
      want_profile="$2"
      shift 2
      ;;
    --out)
      [ $# -ge 2 ] || die "$usage"
      out="$2"
      shift 2
      ;;
    --steps)
      [ $# -ge 2 ] || die "$usage"
      steps="$2"
      isint "$steps" || die "edit: --steps не число"
      shift 2
      ;;
    --seed)
      [ $# -ge 2 ] || die "$usage"
      seed="$2"
      isint "$seed" || die "edit: --seed не число"
      shift 2
      ;;
    -*) die "edit: неизвестный флаг '$1' — $usage" ;;
    *)
      if [ -z "$image" ]; then image="$1"; elif [ -z "$prompt" ]; then prompt="$1"; else die "$usage"; fi
      shift
      ;;
    esac
  done
  [ -n "$image" ] && [ -n "$prompt" ] || die "$usage"
  [ -f "$image" ] && [ -s "$image" ] || die "edit: картинки нет/пустая: '$image'"
  head -c 4 "$image" | od -An -tx1 | tr -d ' \n' | grep -q 89504e47 ||
    die "edit: '$image' не похож на PNG (нет магии) — пока только PNG"
  local active
  active=$(canon_get GENCTL_PROFILE)
  if [ -n "$want_profile" ] && [ "$want_profile" != "$active" ]; then
    die "сервер поднят с профилем '${active:-—}', а просят '$want_profile' — genctl stop && genctl start $want_profile"
  fi
  require_medium_image edit
  local port
  port=$(canon_get GENCTL_PORT)
  [ -n "$port" ] || port="$GENCTL_PORT_DEFAULT"
  if ! curl -fsS --max-time 3 "http://127.0.0.1:$port/health" >/dev/null 2>&1; then
    die "сервер не жив — подними явно: genctl start ${active:-<профиль>}"
  fi

  local body img_b64
  img_b64=$(base64 -w 0 "$image")
  body="{\"prompt\":\"$(json_escape "$prompt")\",\"image\":\"$img_b64\""
  [ -n "$steps" ] && body="$body,\"steps\":$steps"
  [ -n "$seed" ] && body="$body,\"seed\":$seed"
  body="$body}"

  local seed_out
  seed_out=$(job_submit_fetch "$port" "/jobs/edit" "$body" "$out") || return 1
  echo "готово: $out ($(du -h "$out" | cut -f1))  $seed_out"
}

# Purpose: общий хвост gen/edit: submit в очередь → поллинг с прогрессом →
#   забор контента (одноразового). Печатает «seed=<s> <N>с». Сетевая
#   (не чистая); отказы — die с рецептом, rc 1.
#
# @param 1: string    # хост-порт
# @param 2: string    # endpoint очереди (/jobs/text2image | /jobs/edit)
# @param 3: string    # JSON-тело
# @param 4: string    # путь сохранения
# @stdout string     # «seed=… N с»
# @returns never
job_submit_fetch() {
  local port="$1" endpoint="$2" body="$3" out="$4"
  local submit id
  # тело через stdin: 1.6 МБ base64 не влезает в один argv (MAX_ARG_STRLEN 128K,
  # факт EXP-001 — «очередь не приняла запрос» был именно этим)
  submit=$(printf '%s' "$body" | curl -fsS --max-time 10 -H 'content-type: application/json' \
    --data-binary @- "http://127.0.0.1:$port$endpoint" 2>/dev/null) ||
    die "очередь не приняла запрос — genctl logs -n 30"
  id=$(printf '%s' "$submit" | grep -o 'job_[a-f0-9]*' | head -n1)
  [ -n "$id" ] || die "в ответе очереди нет id: $(printf '%s' "$submit" | head -c 200)"

  local waited=0 job status seed_out
  printf 'Генерирую (job %s)…\n' "$id"
  while :; do
    if job=$(curl -fsS --max-time 5 "http://127.0.0.1:$port/jobs/$id" 2>/dev/null); then
      status=$(parse_job_status "$job")
      case "$status" in
      completed) break ;;
      failed) die "job провалился — детали: genctl logs -n 30; job: $(printf '%s' "$job" | head -c 300)" ;;
      canceled) die "job отменён сервером" ;;
      esac
      printf '\r  %s' "$(parse_job_progress "$job")"
    fi
    sleep 2
    waited=$((waited + 2))
    [ "$waited" -lt "${GENCTL_GEN_TIMEOUT:-900}" ] ||
      die "gen: потолок ожидания (${GENCTL_GEN_TIMEOUT:-900} с) — genctl logs -n 30"
  done
  printf '\n'
  seed_out=$(printf '%s' "$job" | grep -o '"seed"[[:space:]]*:[[:space:]]*-\?[0-9]*' | head -n1 | grep -oE '\-?[0-9]+$')

  # контент отдаётся ОДИН раз (api.md: выдача удаляет артефакт)
  [ -n "$out" ] || out="$OUTPUT_DIR/gen-$(ts).png"
  mkdir -p "$(dirname "$out")"
  curl -fsS --max-time 60 "http://127.0.0.1:$port/jobs/$id/content" -o "$out" ||
    die "контент job не забрался — genctl logs -n 30"
  printf 'seed=%s %dс\n' "${seed_out:-—}" "$waited"
}

# Purpose: cmd mesh <картинка> [флаги] — картинка → 3D-меш через ЖИВОЙ
#   mesh-сервер (профиль medium=mesh, hunyuan3d21; SPEC §6: сервер не
#   поднимаем). Тело через job_submit_fetch: base64 в argv не влезает
#   (факт EXP-001). PNG-магию не проверяем — движок принимает любую картинку
#   (Picture = base64 bytes).
#
# @param 1: string    # файл картинки
# @flags --out F --steps N --seed N --format glb|obj|stl
# @returns never
cmd_mesh() {
  local usage='использование: genctl mesh <картинка> [--out F] [--steps N] [--seed N] [--format glb|obj|stl]'
  local image="" out="" steps="" seed="" format="glb"
  while [ $# -gt 0 ]; do
    case "$1" in
    --out)
      [ $# -ge 2 ] || die "$usage"
      out="$2"
      shift 2
      ;;
    --steps)
      [ $# -ge 2 ] || die "$usage"
      steps="$2"
      isint "$steps" || die "mesh: --steps не число"
      shift 2
      ;;
    --seed)
      [ $# -ge 2 ] || die "$usage"
      seed="$2"
      isint "$seed" || die "mesh: --seed не число"
      shift 2
      ;;
    --format)
      [ $# -ge 2 ] || die "$usage"
      case "$2" in
      glb | obj | stl) ;;
      *) die "mesh: --format ждёт glb|obj|stl (получено '$2')" ;;
      esac
      format="$2"
      shift 2
      ;;
    -*) die "mesh: неизвестный флаг '$1' — $usage" ;;
    *)
      [ -z "$image" ] || die "$usage"
      image="$1"
      shift
      ;;
    esac
  done
  [ -n "$image" ] || die "$usage"
  [ -f "$image" ] && [ -s "$image" ] || die "mesh: картинки нет/пустая: '$image'"
  local active
  active=$(canon_get GENCTL_PROFILE)
  [ -n "$active" ] || die "mesh: активного профиля нет — подними mesh-сервер: genctl start hunyuan3d21"
  profile_load "$active"
  [ "$GENCTL_MEDIUM" = "mesh" ] ||
    die "mesh: активный профиль '$active' рисует картинки, а не 3D. Подними mesh-сервер: genctl stop && genctl start hunyuan3d21 (картинки вернутся тем же stop/start)"
  local port
  port=$(canon_get GENCTL_PORT)
  [ -n "$port" ] || port="$GENCTL_PORT_DEFAULT"
  if ! curl -fsS --max-time 3 "http://127.0.0.1:$port/health" >/dev/null 2>&1; then
    die "сервер не жив — подними явно: genctl start hunyuan3d21 (подъём = минуты компиляции, поэтому только явно)"
  fi

  local b64 body
  b64=$(base64 -w0 "$image")
  body="{\"image\":\"$b64\",\"output_format\":\"$format\""
  [ -n "$steps" ] && body="$body,\"steps\":$steps"
  [ -n "$seed" ] && body="$body,\"seed\":$seed"
  body="$body}"

  [ -n "$out" ] || out="$OUTPUT_DIR/mesh-$(ts).$format"
  job_submit_fetch "$port" "/jobs/mesh" "$body" "$out"
}

# Purpose: cmd video "промпт" [флаги] — клип через ЖИВОЙ видео-сервер
#   (профиль medium=video; SPEC §6: сервер не поднимаем). T2V по умолчанию;
#   --image = первый кадр (I2V), --end-image = и последний (FLF2V, ltx25).
#   Тело через job_submit_fetch: base64 в argv не влезает (факт EXP-001).
#   --duration не даём: сервер сам округляет frames до лестницы кодека.
#
# @param 1: string    # промпт
# @flags --image F --end-image F --out F --frames N --fps N --steps N --seed N --size WxH --format mp4|webm
# @returns never
cmd_video() {
  local usage='использование: genctl video "промпт" [--image F] [--end-image F] [--out F] [--frames N] [--fps N] [--steps N] [--guidance F] [--seed N] [--size WxH] [--format mp4|webm]'
  local prompt="" image="" end_image="" out="" frames="" fps="" steps="" guidance="" seed="" size="" format="mp4"
  while [ $# -gt 0 ]; do
    case "$1" in
    --image)
      [ $# -ge 2 ] || die "$usage"
      image="$2"
      shift 2
      ;;
    --end-image)
      [ $# -ge 2 ] || die "$usage"
      end_image="$2"
      shift 2
      ;;
    --out)
      [ $# -ge 2 ] || die "$usage"
      out="$2"
      shift 2
      ;;
    --frames)
      [ $# -ge 2 ] || die "$usage"
      frames="$2"
      isint "$frames" || die "video: --frames не число"
      shift 2
      ;;
    --fps)
      [ $# -ge 2 ] || die "$usage"
      fps="$2"
      isint "$fps" || die "video: --fps не число"
      shift 2
      ;;
    --steps)
      [ $# -ge 2 ] || die "$usage"
      steps="$2"
      isint "$steps" || die "video: --steps не число"
      shift 2
      ;;
    --seed)
      [ $# -ge 2 ] || die "$usage"
      seed="$2"
      isint "$seed" || die "video: --seed не число"
      shift 2
      ;;
    --guidance)
      [ $# -ge 2 ] || die "$usage"
      guidance="$2"
      case "$guidance" in
      '' | *[!0-9.]*) die "video: --guidance ждёт число (например 1.0 для turbo)" ;;
      esac
      shift 2
      ;;
    --size)
      [ $# -ge 2 ] || die "$usage"
      size="$2"
      shift 2
      ;;
    --format)
      [ $# -ge 2 ] || die "$usage"
      case "$2" in
      mp4 | webm) ;;
      *) die "video: --format ждёт mp4|webm (получено '$2')" ;;
      esac
      format="$2"
      shift 2
      ;;
    -*) die "video: неизвестный флаг '$1' — $usage" ;;
    *)
      [ -z "$prompt" ] || die "$usage"
      prompt="$1"
      shift
      ;;
    esac
  done
  [ -n "$prompt" ] || die "$usage"
  local f
  for f in "$image" "$end_image"; do
    [ -z "$f" ] || {
      [ -f "$f" ] && [ -s "$f" ] || die "video: картинки нет/пустая: '$f'"
    }
  done
  local active
  active=$(canon_get GENCTL_PROFILE)
  [ -n "$active" ] || die "video: активного профиля нет — подними видео-сервер: genctl start wan22"
  profile_load "$active"
  [ "$GENCTL_MEDIUM" = "video" ] ||
    die "video: активный профиль '$active' — медиум '$GENCTL_MEDIUM', не видео. Подними видео-сервер: genctl stop && genctl start wan22 (видео-профили: wan22, wan22-14b, ltx25)"
  # рецепт турбо — из профиля (EXP-V1: движковый дефолт = base-рецепт, на
  # дистилляте он даёт «кислотный» кадр; turbo-рецепт обязан ехать в запросе)
  [ -n "$steps" ] || steps="${GENCTL_VIDEO_STEPS:-}"
  [ -n "$guidance" ] || guidance="${GENCTL_VIDEO_GUIDANCE:-}"
  local port
  port=$(canon_get GENCTL_PORT)
  [ -n "$port" ] || port="$GENCTL_PORT_DEFAULT"
  if ! curl -fsS --max-time 3 "http://127.0.0.1:$port/health" >/dev/null 2>&1; then
    die "сервер не жив — подними явно: genctl start wan22 (подъём = минуты компиляции, поэтому только явно)"
  fi

  local body img_b64
  body="{\"prompt\":\"$(json_escape "$prompt")\""
  if [ -n "$image" ]; then
    img_b64=$(base64 -w0 "$image")
    body="$body,\"image\":\"$img_b64\""
  fi
  if [ -n "$end_image" ]; then
    img_b64=$(base64 -w0 "$end_image")
    body="$body,\"end_image\":\"$img_b64\""
  fi
  if [ -n "$size" ]; then
    local w h
    w="${size%x*}"
    h="${size#*x}"
    if ! isint "$w" || ! isint "$h"; then
      die "video: --size ждёт WxH, например 704x480 (получено '$size')"
    fi
    body="$body,\"width\":$w,\"height\":$h"
  fi
  [ -n "$frames" ] && body="$body,\"frames\":$frames"
  [ -n "$fps" ] && body="$body,\"fps\":$fps"
  [ -n "$steps" ] && body="$body,\"steps\":$steps"
  [ -n "$guidance" ] && body="$body,\"guidance_scale\":$guidance"
  [ -n "$seed" ] && body="$body,\"seed\":$seed"
  body="$body,\"output_format\":\"$format\"}"

  [ -n "$out" ] || out="$OUTPUT_DIR/video-$(ts).$format"
  job_submit_fetch "$port" "/jobs/video" "$body" "$out"
}

# Purpose: cmd ui — URL web-UI живого сервера (UI встроен в thenoise).
cmd_ui() {
  local port
  port=$(canon_get GENCTL_PORT)
  [ -n "$port" ] || port="$GENCTL_PORT_DEFAULT"
  curl -fsS --max-time 3 "http://127.0.0.1:$port/health" >/dev/null 2>&1 ||
    die "сервер не жив — genctl start <профиль>"
  local ip
  ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  echo "UI:    http://localhost:$port/"
  [ -n "$ip" ] && echo "LAN:   http://$ip:$port/"
  return 0
}

# Purpose: cmd doctor — окружение: podman/GPU/группы/порт/RAM/диск/образ/
#   веса профилей/юниты/linger. rc 1 = есть жёсткий FAIL.
#
# @returns integer
cmd_doctor() {
  local fails=0
  chk() { # <ok|FAIL|WARN> <текст>
    if [ "$1" = FAIL ]; then
      fails=$((fails + 1))
      printf '  ✗ %s\n' "$2"
    elif [ "$1" = WARN ]; then
      printf '  ! %s\n' "$2"
    else printf '  ✓ %s\n' "$2"; fi
  }
  echo "genctl doctor"
  echo "— зависимости/GPU —"
  if command -v podman >/dev/null; then
    chk OK "podman: $(podman --version 2>/dev/null)"
  else
    chk FAIL "podman нет — sudo apt-get install podman"
  fi
  if [ -e /dev/kfd ] && [ -e /dev/dri ]; then
    chk OK "/dev/kfd, /dev/dri на месте"
    if [ -w /dev/kfd ]; then
      chk OK "доступ к /dev/kfd есть"
    else chk FAIL "нет доступа к /dev/kfd — юзера в группу $(kfd_gid) + перелогин"; fi
  else
    chk FAIL "нет /dev/kfd,/dev/dri — не ROCm машина"
  fi
  if command -v python3 >/dev/null; then
    chk OK "python3: $(python3 --version 2>&1)"
  else
    chk FAIL "python3 нет"
  fi
  echo "— ресурсы —"
  mkdir -p "$DATA_DIR"
  local free
  free=$(ram_available_gib)
  local p
  for p in $(profile_list); do
    # shellcheck disable=SC1090
    source "$PROFILES_DIR/$p.sh"
    if [ "$free" -ge "$GENCTL_RAM_GATE_GIB" ]; then
      chk OK "RAM: свободно ${free} GiB ≥ гейт $p (${GENCTL_RAM_GATE_GIB} GiB)"
    else
      chk WARN "RAM: свободно ${free} GiB < гейт $p (${GENCTL_RAM_GATE_GIB} GiB) — старт $p потребует освобождения"
    fi
  done
  chk OK "диск на $DATA_DIR: $(df -h "$DATA_DIR" 2>/dev/null | awk 'NR==2{print $4" свободно"}')"
  echo "— стек —"
  if podman image exists "$GENCTL_IMAGE"; then
    chk OK "образ $GENCTL_IMAGE"
  else
    chk WARN "образ не скачан (придёт при первом start)"
  fi
  local p2
  for p2 in $(profile_list); do
    # shellcheck disable=SC1090
    source "$PROFILES_DIR/$p2.sh"
    if weights_present "$GENCTL_CHECK_FILE"; then
      chk OK "веса $p2: $(host_check_file "$GENCTL_CHECK_FILE")"
    else
      chk WARN "веса $p2 не скачаны (~${GENCTL_MODEL_GB} GB при первом start/pull)"
    fi
  done
  if systemctl --user is-enabled genctl-watchdog.timer >/dev/null 2>&1; then
    chk OK "watchdog-таймер включён"
  else
    chk WARN "watchdog-таймер не включён (start включит)"
  fi
  if loginctl show-user "$(id -un)" --property=Linger 2>/dev/null | grep -q yes; then
    chk OK "linger включён"
  else
    chk WARN "linger выключен (start включит)"
  fi
  echo
  if [ "$fails" -eq 0 ]; then echo "FAIL: 0"; else
    echo "FAIL: $fails"
    return 1
  fi
  return 0
}

# Purpose: cmd uninstall [--purge-models] [--purge-image] [--yes] — снять
#   привязки к машине (SPEC §6): юниты, контейнер, volume, маркер, канон.
#   Клон и .data (кроме purge-models) не трогаются.
#
# @returns integer
cmd_uninstall() {
  local purge_models=0 purge_image=0
  while [ $# -gt 0 ]; do
    case "$1" in
    --purge-models)
      purge_models=1
      shift
      ;;
    --purge-image)
      purge_image=1
      shift
      ;;
    --yes)
      # shellcheck disable=SC2034  # читает ask() из common.sh
      ASSUME_YES=1
      shift
      ;;
    *) die "неизвестный флаг uninstall: '$1' (доступны: --purge-models --purge-image --yes)" ;;
    esac
  done
  if ! ask "Снимаю привязки genctl к машине (юниты, контейнер, volume). Продолжить?"; then
    echo "отменено"
    return 0
  fi
  cmd_stop || true
  podman volume rm "$CACHE_VOLUME" >/dev/null 2>&1 || true
  if [ "$purge_models" = 1 ]; then
    rm -rf "$MODELS_DIR"
    echo "модели удалены: $MODELS_DIR"
  fi
  if [ "$purge_image" = 1 ]; then
    podman rmi "$GENCTL_IMAGE" >/dev/null 2>&1 || true
  fi
  rm -f "$CANON_ENV"
  echo "uninstall DONE (клон и .data не тронуты)"
  return 0
}

# Purpose: cmd watch [--interval N] — дашборд (python3-stdlib TUI; SPEC §8).
cmd_watch() {
  local usage="использование: genctl watch [--interval N]" interval="${GENCTL_WATCH_INTERVAL_DEFAULT:-2}"
  while [ $# -gt 0 ]; do
    case "$1" in
    --interval=*) interval="${1#*=}" ;;
    --interval)
      [ $# -ge 2 ] || die "$usage"
      interval="$2"
      shift
      ;;
    *) die "watch: неизвестный аргумент '$1' — $usage" ;;
    esac
    shift
  done
  isint "$interval" || die "watch: интервал должен быть целым числом секунд, получено '$interval'"
  [ "$interval" -ge 1 ] || die "watch: интервал должен быть ≥ 1 с"
  local container
  container=$(canon_get GENCTL_CONTAINER)
  [ -n "$container" ] || die "стек ни разу не запускался — genctl start <профиль>"
  GENCTL_WATCH_PORT="$(canon_get GENCTL_PORT)" GENCTL_WATCH_INTERVAL="$interval" \
  GENCTL_WATCH_CONTAINER="$container" GENCTL_WATCH_PROFILE="$(canon_get GENCTL_PROFILE)" \
  GENCTL_WATCH_MODELS_DIR="$MODELS_DIR" GENCTL_WATCH_CACHE_VOLUME="$CACHE_VOLUME" \
    exec python3 "$CORE_DIR/tpl/python/watch.py"
}
