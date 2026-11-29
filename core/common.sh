# shellcheck shell=bash
# ── common helpers: log/errors/numbers/RAM (core, engine-independent) ───────

# Purpose: prints "== text" with ANSI framing (a step header).
#
# @param 1..N: string[] # text (concatenated)
# @stdout string        # an "== …" line
log() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }

# Purpose: a warning to stderr (yellow).
warn() { printf '\033[1;33m!! %s\033[0m\n' "$*" >&2; }

# Purpose: a loud refusal with an action recipe; rc 1 (a user error;
#   SPEC/conventions: 1 — user, >=2 — internal).
#
# @param 1..N: string[] # message + recipe
# @stderr string
# @returns never
die() {
  printf '\033[1;31m✗ %s\033[0m\n' "$*" >&2
  exit 1
}

# Purpose: an internal error (a bug, not the user) — rc 2.
die2() {
  printf '\033[1;31m✗ internal error: %s\033[0m\n' "$*" >&2
  exit 2
}

# Purpose: is the string an integer?
#
# @param 1: string
# @returns integer   # 0 = integer
isint() { case "$1" in '' | *[!0-9]*) return 1 ;; *) return 0 ;; esac }

# Purpose: a yes/no confirmation; non-TTY without ASSUME_YES — auto-no
#   (the uninstall pattern).
#
# @param 1: string   # the question
# @stdout string    # the question
# @returns integer  # 0 = yes
ask() {
  [ "${ASSUME_YES:-0}" = 1 ] && return 0
  [ -t 0 ] || return 1
  printf '%s [y/N] ' "$1"
  read -r a
  case "$a" in y | Y | yes | Yes) return 0 ;; *) return 1 ;; esac
}

# Purpose: free RAM in whole GiB — MemAvailable (the Halo unified pool:
#   this IS the machine's "video memory").
#
# Limitations/assumptions: the /proc/meminfo path is overridden by
#   GENCTL_MEMINFO (tests); fractional values are floored (conservative).
#
# @stdout integer    # whole GiB
# @returns integer   # always 0 (missing file — die2)
ram_available_gib() {
  local f="${GENCTL_MEMINFO:-/proc/meminfo}" kb
  kb=$(awk '/^MemAvailable:/ {print $2; exit}' "$f" 2>/dev/null) || true
  [ -n "$kb" ] || die2 "cannot read MemAvailable from $f"
  echo $((kb / 1048576))
}

# Purpose: megapixels of a WxH resolution — "W H" on stdin/arguments.
#
# @param 1: integer  # width
# @param 2: integer  # height
# @stdout string    # MP with one decimal (768x1024 → "0.8")
# @returns integer  # 0; non-numbers → 2
mp_of() {
  isint "${1:-}" && isint "${2:-}" || return 2
  awk -v w="$1" -v h="$2" 'BEGIN { printf "%.1f", (w*h)/1000000 }'
}

# Purpose: a timestamp for file names (gen-…png, logs).
#
# @stdout string    # YYYYmmdd-HHMMSS
# @returns integer
ts() { date +%Y%m%d-%H%M%S; }

# Purpose: JSON-escaping a string (a prompt into a POST body) — quotes,
#   backslash, newlines; sufficient for text prompts.
#
# @param 1: string
# @stdout string    # the escaped string WITHOUT outer quotes
# @returns integer
json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk '{printf "%s\\n", $0} END {printf ""}' | sed -e 's/\\n$//'
}
