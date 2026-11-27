#!/usr/bin/env bats
load 'helpers'
# Суит 06: парсеры health/jobs (чистые функции на fixture-строках api.md).

setup() { setup_core; }
teardown() { teardown_core; }

@test "parse_health: схема факта EXP-001 — models[] + capabilities.image.i2i" {
  run parse_health '{"status":"ok","models":["anima"],"medium":"image","capabilities":{"kv_cache":false,"image":{"t2i":true,"i2i":true},"upscale":true}}'
  [ "$status" -eq 0 ]
  [[ "$output" == "model=anima editing=true" ]]
}

@test "parse_health: пустой models[] — пустые поля, rc 0" {
  run parse_health '{"status":"loading","models":[]}'
  [ "$status" -eq 0 ]
  [[ "$output" == "model= editing=" ]]
}

@test "parse_jobs_summary: счётчики статусов + последний job" {
  local body='[{"id":"job_1","status":"completed"},{"id":"job_2","status":"running","progress":{"stage":"sampling","step":6,"of":8}},{"id":"job_3","status":"queued"}]'
  run parse_jobs_summary "$body"
  [ "$status" -eq 0 ]
  [[ "$output" == *"queued=1 running=1 completed=1"* ]]
  [[ "$output" == *"last=job_3:queued:-/-/-"* ]]
}

@test "parse_jobs_summary: пустая очередь" {
  run parse_jobs_summary '[]'
  [[ "$output" == *"queued=0 running=0 completed=0 last=-"* ]]
}

@test "parse_jobs_summary: мусор вместо JSON — деградация, не падение" {
  run parse_jobs_summary '<html>502</html>'
  [ "$status" -eq 0 ]
  [[ "$output" == *"queued=0 running=0 completed=0"* ]]
}

@test "parse_job_status: все статусы api.md" {
  [ "$(parse_job_status '{"id":"j","status":"queued"}')" = "queued" ]
  [ "$(parse_job_status '{"id":"j","status":"running"}')" = "running" ]
  [ "$(parse_job_status '{"id":"j","status":"completed"}')" = "completed" ]
  [ "$(parse_job_status '{"id":"j","status":"failed","error":"x"}')" = "failed" ]
  [ "$(parse_job_status '{"id":"j","status":"canceled"}')" = "canceled" ]
  [ -z "$(parse_job_status 'garbage')" ]
}

@test "parse_job_progress: stage/step/of" {
  run parse_job_progress '{"progress":{"stage":"sampling","step":6,"of":8},"status":"running"}'
  [ "$output" = "sampling 6/8" ]
}

@test "parse_job_progress: без progress — плейсхолдеры" {
  run parse_job_progress '{"status":"queued"}'
  [ "$output" = "— -/-" ]
}

@test "cmd_edit: нет картинки — rc 1 с рецептом" {
  canon_write qwen21-int8 8090 0.0.0.0 genctl-qwen21-int8
  run bash -c "cd $TEST_TMP && GENCTL_DIR=$STACK_DIR $STACK_DIR/genctl edit nope.png 'инструкция'"
  [ "$status" -eq 1 ]
  [[ "$output" == *"картинки нет"* ]]
}

@test "cmd_edit: не-PNG — rc 1" {
  canon_write qwen21-int8 8090 0.0.0.0 genctl-qwen21-int8
  printf 'not a png at all here' >"$TEST_TMP/fake.png"
  run bash -c "cd $TEST_TMP && GENCTL_DIR=$STACK_DIR $STACK_DIR/genctl edit fake.png 'инструкция'"
  [ "$status" -eq 1 ]
  [[ "$output" == *"не похож на PNG"* ]]
}
