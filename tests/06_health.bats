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
