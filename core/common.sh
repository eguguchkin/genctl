# shellcheck shell=bash
# ── общие помощники: лог/ошибки/числа/RAM (ядро, движко-независимое) ─────────

# Purpose: печатает «== текст» с ANSI-обрамлением (заголовок шага).
#
# @param 1..N: string[] # текст (склеивается)
# @stdout string        # строка «== …»
log() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }

# Purpose: предупреждение в stderr (жёлтым).
warn() { printf '\033[1;33m!! %s\033[0m\n' "$*" >&2; }

# Purpose: громкий отказ с рецептом действия; rc 1 (пользовательская ошибка,
#   SPEC/конвенции: 1 — пользователь, ≥2 — внутренняя).
#
# @param 1..N: string[] # сообщение + рецепт
# @stderr string
# @returns never
die() {
  printf '\033[1;31m✗ %s\033[0m\n' "$*" >&2
  exit 1
}

# Purpose: внутренняя ошибка (баг, не пользователь) — rc 2.
die2() {
  printf '\033[1;31m✗ внутренняя ошибка: %s\033[0m\n' "$*" >&2
  exit 2
}

# Purpose: строка — целое число?
#
# @param 1: string
# @returns integer   # 0 = целое
isint() { case "$1" in '' | *[!0-9]*) return 1 ;; *) return 0 ;; esac }

# Purpose: подтверждение «да/нет»; не-TTY без ASSUME_YES — авто-нет
#   (паттерн llmctl uninstall).
#
# @param 1: string   # вопрос
# @stdout string    # вопрос
# @returns integer  # 0 = да
ask() {
  [ "${ASSUME_YES:-0}" = 1 ] && return 0
  [ -t 0 ] || return 1
  printf '%s [y/N] ' "$1"
  read -r a
  case "$a" in y | Y | да | Да) return 0 ;; *) return 1 ;; esac
}

# Purpose: свободная RAM в целых GiB — MemAvailable (единый пул Halo:
#   это и есть «видеопамять» машины).
#
# Limitations/assumptions: путь /proc/meminfo переопределяется
#   GENCTL_MEMINFO (тесты); дробное отбрасывается вниз (консервативно).
#
# @stdout integer    # целые GiB
# @returns integer   # всегда 0 (нет файла — die2)
ram_available_gib() {
  local f="${GENCTL_MEMINFO:-/proc/meminfo}" kb
  kb=$(awk '/^MemAvailable:/ {print $2; exit}' "$f" 2>/dev/null) || true
  [ -n "$kb" ] || die2 "не могу прочитать MemAvailable из $f"
  echo $((kb / 1048576))
}

# Purpose: мегапиксели разрешения WxH — «W H» на stdin/аргументах.
#
# @param 1: integer  # width
# @param 2: integer  # height
# @stdout string    # MP с одним знаком (768x1024 → «0.8»)
# @returns integer  # 0; не-числа → 2
mp_of() {
  isint "${1:-}" && isint "${2:-}" || return 2
  awk -v w="$1" -v h="$2" 'BEGIN { printf "%.1f", (w*h)/1000000 }'
}

# Purpose: таймштамп для имён файлов (gen-…png, логи).
#
# @stdout string    # YYYYmmdd-HHMMSS
# @returns integer
ts() { date +%Y%m%d-%H%M%S; }

# Purpose: JSON-экранирование строки (пrompt в тело POST) — кавычки,
#   backslash, переводы строк; достаточны для текстовых промптов.
#
# @param 1: string
# @stdout string    # экранированная строка БЕЗ внешних кавычек
# @returns integer
json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk '{printf "%s\\n", $0} END {printf ""}' | sed -e 's/\\n$//'
}
