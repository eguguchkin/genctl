# shellcheck shell=bash
# ── состояние машины: канон активного профиля + маркер явного stop ───────────
# Канон — .env в корне клона (клон = стек; llmctl-паттерн). Маркер
# .data/.stopped = «пользователь сказал stop»: watchdog молчит, ребут
# автостарт не поднимает (SPEC §7).

# Purpose: записать канон активного стека (перезапись целиком).
#
# Side effects: writes $CANON_ENV (KEY=VALUE построчно); mkdir -p $DATA_DIR.
#
# @param 1: string   # GENCTL_PROFILE
# @param 2: string   # GENCTL_PORT
# @param 3: string   # GENCTL_BIND
# @param 4: string   # GENCTL_CONTAINER
canon_write() {
  mkdir -p "$DATA_DIR"
  cat >"$CANON_ENV" <<EOF
GENCTL_PROFILE=$1
GENCTL_PORT=$2
GENCTL_BIND=$3
GENCTL_CONTAINER=$4
EOF
}

# Purpose: прочитать поле канона ('' = канона нет / поля нет).
#
# @param 1: string    # имя поля (GENCTL_PROFILE|GENCTL_PORT|GENCTL_BIND|GENCTL_CONTAINER)
# @stdout string
# @returns integer   # всегда 0
canon_get() {
  [ -f "$CANON_ENV" ] || return 0
  local line
  line=$(grep -m1 "^$1=" "$CANON_ENV" 2>/dev/null) || return 0
  printf '%s\n' "${line#*=}"
}

# Purpose: маркер явного stop — touch/check/remove.
#
# Side effects: creates/removes $STOP_MARKER.
marker_touch() {
  mkdir -p "$DATA_DIR"
  : >"$STOP_MARKER"
}
marker_remove() { rm -f "$STOP_MARKER"; }
marker_exists() { [ -e "$STOP_MARKER" ]; }

# Purpose: путь к файлу весов профиля на хосте (для «скачано ли?»).
#
# @param 1: string    # GENCTL_CHECK_FILE профиля (путь относительно /models)
# @stdout string     # хост-путь
# @returns integer
host_check_file() { printf '%s/%s\n' "$MODELS_DIR" "$1"; }

# Purpose: скачан ли профиль (главный файл весов существует).
#
# @param 1: string    # GENCTL_CHECK_FILE профиля
# @returns integer   # 0 = есть
weights_present() { [ -s "$(host_check_file "$1")" ]; }
