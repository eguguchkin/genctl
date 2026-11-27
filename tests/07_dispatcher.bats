#!/usr/bin/env bats
load 'helpers'
# Суит 07: watch-панель (selfcheck) + диспетчер (usage/неизвестная команда).

setup() { setup_core; }
teardown() { teardown_core; }

@test "watch.py --selfcheck: rc 0, SELFCHECK: OK" {
  run python3 "$CORE_DIR/tpl/python/watch.py" --selfcheck
  [ "$status" -eq 0 ]
  [[ "$output" == *"SELFCHECK: OK"* ]]
}

@test "диспетчер: голый вызов печатает usage по-русски" {
  run "$STACK_DIR/genctl"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Команды:"* ]]
  [[ "$output" == *"start <профиль>"* ]]
}

@test "диспетчер: неизвестная команда — rc 1 со списком" {
  run "$STACK_DIR/genctl" fizz
  [ "$status" -eq 1 ]
  [[ "$output" == *"неизвестная команда"* ]]
  [[ "$output" == *"doctor"* ]]
}

@test "диспетчер: stop без канона — «не запущено», rc 0" {
  run "$STACK_DIR/genctl" stop
  [ "$status" -eq 0 ]
  [[ "$output" == *"не запущено"* ]]
}
