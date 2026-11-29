#!/usr/bin/env bats
load 'helpers'
# Suite 05: watchdog — the decision table + cmd__watchdog wiring (faux podman/systemctl).

setup() {
  setup_core
  FAUX="$TEST_TMP/bin"
  mkdir -p "$FAUX"
  cat >"$FAUX/podman" <<'FAUX'
#!/usr/bin/env bash
case "$1 $2" in
  "ps --format") exit 0 ;;                      # nothing running
  "container exists") [[ "$3" == *present* ]] && exit 0 || exit 1 ;;
  *) exit 0 ;;
esac
FAUX
  cat >"$FAUX/systemctl" <<'FAUX'
#!/usr/bin/env bash
echo "systemctl $*" >> "$GENCTL_DATA_DIR/systemctl.log"
exit 0
FAUX
  chmod +x "$FAUX/podman" "$FAUX/systemctl"
  PATH="$FAUX:$PATH"
}

teardown() { teardown_core; }

@test "watchdog_decide: full decision table (SPEC §7)" {
  [ "$(watchdog_decide 1 running)" = noop ]         # marker: alive — stay silent
  [ "$(watchdog_decide 1 exited)" = noop ]          # marker: suppress everything
  [ "$(watchdog_decide 0 running)" = noop ]         # alive — nothing
  [ "$(watchdog_decide 0 exited)" = start ]         # crashed → start via the unit
  [ "$(watchdog_decide 0 missing)" = missing-noop ] # no container — do not create one
  [ "$(watchdog_decide 1 missing)" = missing-noop ]
}

@test "cmd__watchdog: no canon — silence" {
  run cmd__watchdog
  [ "$status" -eq 0 ]
  [ ! -e "$LOG_DIR/watchdog.log" ]
}

@test "cmd__watchdog: crashed container without marker → systemctl start genctl.service" {
  canon_write anima 8090 0.0.0.0 genctl-present
  run cmd__watchdog
  [ "$status" -eq 0 ]
  grep -q "systemctl --user start genctl.service" "$DATA_DIR/systemctl.log"
  grep -q "starting" "$LOG_DIR/watchdog.log"
}

@test "cmd__watchdog: explicit-stop marker → unit untouched" {
  canon_write anima 8090 0.0.0.0 genctl-present
  marker_touch
  run cmd__watchdog
  [ "$status" -eq 0 ]
  [ ! -e "$DATA_DIR/systemctl.log" ]
}

@test "cmd__watchdog: container missing → empty (do not create)" {
  canon_write anima 8090 0.0.0.0 genctl-absent
  run cmd__watchdog
  [ "$status" -eq 0 ]
  [ ! -e "$DATA_DIR/systemctl.log" ]
}
