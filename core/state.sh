# shellcheck shell=bash
# ── machine state: the active profile's canon + the explicit-stop marker ────
# The canon — .env at the clone root (the clone = the stack). The
# .data/.stopped marker = "the user said stop": the watchdog stays silent
# and a reboot brings no autostart (SPEC §7).

# Purpose: write the active stack's canon (a full overwrite).
#
# Side effects: writes $CANON_ENV (KEY=VALUE line by line); mkdir -p $DATA_DIR.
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

# Purpose: read a canon field ('' = no canon / no field).
#
# @param 1: string    # field name (GENCTL_PROFILE|GENCTL_PORT|GENCTL_BIND|GENCTL_CONTAINER)
# @stdout string
# @returns integer   # always 0
canon_get() {
  [ -f "$CANON_ENV" ] || return 0
  local line
  line=$(grep -m1 "^$1=" "$CANON_ENV" 2>/dev/null) || return 0
  printf '%s\n' "${line#*=}"
}

# Purpose: the explicit-stop marker — touch/check/remove.
#
# Side effects: creates/removes $STOP_MARKER.
marker_touch() {
  mkdir -p "$DATA_DIR"
  : >"$STOP_MARKER"
}
marker_remove() { rm -f "$STOP_MARKER"; }
marker_exists() { [ -e "$STOP_MARKER" ]; }

# Purpose: the host path of the profile's weights file (for "is it downloaded?").
#
# @param 1: string    # the profile's GENCTL_CHECK_FILE (a path relative to /models)
# @stdout string     # the host path
# @returns integer
host_check_file() { printf '%s/%s\n' "$MODELS_DIR" "$1"; }

# Purpose: is the profile downloaded (the main weights file exists).
#
# @param 1: string    # the profile's GENCTL_CHECK_FILE
# @returns integer   # 0 = present
weights_present() { [ -s "$(host_check_file "$1")" ]; }
