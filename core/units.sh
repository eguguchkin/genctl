# shellcheck shell=bash
# ── автозапуск: systemd-user юниты + watchdog + linger (llmctl-паттерн) ──────
# Watchdog — мозг: маркер явного stop → молчание; контейнер существует, но не
# running → start через юнит. genctl.service НЕ enabled (иначе ребут поднимет
# контейнер вопреки маркеру); включён только таймер.

UNIT_DIR="${GENCTL_UNIT_DIR:-$HOME/.config/systemd/user}"

# Purpose: РЕШЕНИЕ watchdog — чистая функция (тесты).
#
# @param 1: string    # marker: 0|1 (явный stop был)
# @param 2: string    # состояние контейнера: running|exited|missing
# @stdout string     # noop | start | missing-noop
# @returns integer   # всегда 0
watchdog_decide() {
  case "$2" in
  running) echo noop ;;
  missing) echo missing-noop ;;
  exited) [ "$1" = 1 ] && echo noop || echo start ;;
  *) echo noop ;;
  esac
}

# Purpose: отрендерить и поставить юниты (после smoke — SPEC §6), таймер
#   enabled, linger on. Idempotent: повторный start перезаписывает файлы.
#
# Side effects: writes $UNIT_DIR/genctl{,-watchdog}.{service,timer};
#   systemctl --user daemon-reload + enable --now таймера; linger.
#
# @param 1: string    # id профиля (в Description)
# @param 2: string    # имя контейнера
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
    warn "enable-linger не прошёл — автозапуск после ребута может не сработать"
}

# Purpose: снять юниты и таймер (stop/uninstall). Ошибки глушим: снятие
#   несуществующих юнитов — не ошибка (idempotent).
#
# Side effects: removes юнит-файлы; daemon-reload; stop таймера.
units_remove() {
  local d="$UNIT_DIR"
  systemctl --user stop genctl-watchdog.timer 2>/dev/null || true
  systemctl --user disable genctl-watchdog.timer 2>/dev/null || true
  rm -f "$d/genctl.service" "$d/genctl-watchdog.service" "$d/genctl-watchdog.timer"
  systemctl --user daemon-reload 2>/dev/null || true
}

# Purpose: cmd _watchdog (вызывается таймером раз в минуту; SPEC §7).
#   Решение — watchdog_decide; контейнер поднимается юнитом (systemctl start).
#   Каждое действие — строка в $LOG_DIR/watchdog.log.
#
# Side effects: appends $LOG_DIR/watchdog.log; may systemctl --user start.
# @returns integer  # всегда 0
cmd__watchdog() {
  local marker container state action
  marker=$(marker_exists && echo 1 || echo 0)
  container=$(canon_get GENCTL_CONTAINER)
  [ -n "$container" ] || return 0
  state=$(c_state "$container")
  action=$(watchdog_decide "$marker" "$state")
  [ "$action" = start ] || return 0
  mkdir -p "$LOG_DIR"
  printf '%s watchdog: %s not running (marker=%s) — старт\n' "$(date -Is)" "$container" "$marker" >>"$LOG_DIR/watchdog.log"
  systemctl --user start genctl.service 2>>"$LOG_DIR/watchdog.log" ||
    printf '%s watchdog: старт не удался\n' "$(date -Is)" >>"$LOG_DIR/watchdog.log"
}
