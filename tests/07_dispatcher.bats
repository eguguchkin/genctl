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

@test "dispatcher: bare call prints usage" {
  run "$STACK_DIR/genctl"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Commands:"* ]]
  [[ "$output" == *"start <profile>"* ]]
}

@test "dispatcher: unknown command — rc 1 with list" {
  run "$STACK_DIR/genctl" fizz
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown command"* ]]
  [[ "$output" == *"doctor"* ]]
}

@test "dispatcher: stop without canon — not running, rc 0" {
  run "$STACK_DIR/genctl" stop
  [ "$status" -eq 0 ]
  [[ "$output" == *"not running"* ]]
}
