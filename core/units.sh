# shellcheck shell=bash
# ── autostart: systemd user units + watchdog + linger ──────
# The watchdog is the brain: an explicit-stop marker → silence; a container
# that exists but is not running → start via the unit. genctl.service is NOT
# enabled (otherwise a reboot would raise the container against the marker);
# only the timer is enabled.

UNIT_DIR="${GENCTL_UNIT_DIR:-$HOME/.config/systemd/user}"

# Purpose: the watchdog DECISION — a pure function (tests).
#
# @param 1: string    # marker: 0|1 (an explicit stop happened)
# @param 2: string    # container state: running|exited|missing
# @stdout string     # noop | start | missing-noop
# @returns integer   # always 0
watchdog_decide() {
  case "$2" in
  running) echo noop ;;
  missing) echo missing-noop ;;
  exited) [ "$1" = 1 ] && echo noop || echo start ;;
  *) echo noop ;;
  esac
}

# Purpose: render and install the units (after smoke — SPEC §6), the timer
#   enabled, linger on. Idempotent: a repeated start rewrites the files.
#
# Side effects: writes $UNIT_DIR/genctl{,-watchdog}.{service,timer};
#   systemctl --user daemon-reload + enable --now of the timer; linger.
#
# @param 1: string    # profile id (into Description)
# @param 2: string    # container name
# @returns never
units_install() {
  local profile="$1" container="$2" d="$UNIT_DIR" tpl="$CORE_DIR/tpl/units"
  mkdir -p "$d"
  sed -e "s/__CONTAINER__/$container/g" -e "s/__PROFILE__/$profile/g" -e "s|__GENCTL__|$GENCTL_BIN|g" \
    "$tpl/genctl.service.tpl" >"$d/genctl.service"
  sed -e "s|__GENCTL__|$GENCTL_BIN|g" <"$tpl/genctl-watchdog.service.tpl" >"$d/genctl-watchdog.service"
  cp "$tpl/genctl-watchdog.timer.tpl" "$d/genctl-watchdog.timer"
  systemctl --user daemon-reload
  systemctl --user enable --now genctl-watchdog.timer
  loginctl enable-linger "$(id -un)" 2>/dev/null ||
    warn "enable-linger failed — autostart after reboot may not work"
}

# Purpose: remove the units and timer (stop/uninstall). Errors are muted:
#   removing nonexistent units is not an error (idempotent).
#
# Side effects: removes unit files; daemon-reload; stops the timer.
units_remove() {
  local d="$UNIT_DIR"
  systemctl --user stop genctl-watchdog.timer 2>/dev/null || true
  systemctl --user disable genctl-watchdog.timer 2>/dev/null || true
  rm -f "$d/genctl.service" "$d/genctl-watchdog.service" "$d/genctl-watchdog.timer"
  systemctl --user daemon-reload 2>/dev/null || true
}

# Purpose: cmd _watchdog (invoked by the timer once a minute; SPEC §7).
#   The decision — watchdog_decide; the container is raised by the unit
#   (systemctl start). Every action appends a line to $LOG_DIR/watchdog.log.
#
# Side effects: appends $LOG_DIR/watchdog.log; may systemctl --user start.
# @returns integer  # always 0
cmd__watchdog() {
  local marker container state action
  marker=$(marker_exists && echo 1 || echo 0)
  container=$(canon_get GENCTL_CONTAINER)
  [ -n "$container" ] || return 0
  state=$(c_state "$container")
  action=$(watchdog_decide "$marker" "$state")
  [ "$action" = start ] || return 0
  mkdir -p "$LOG_DIR"
  printf '%s watchdog: %s not running (marker=%s) — starting\n' "$(date -Is)" "$container" "$marker" >>"$LOG_DIR/watchdog.log"
  systemctl --user start genctl.service 2>>"$LOG_DIR/watchdog.log" ||
    printf '%s watchdog: start failed\n' "$(date -Is)" >>"$LOG_DIR/watchdog.log"
}
