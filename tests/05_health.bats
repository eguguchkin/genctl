#!/usr/bin/env bats
load 'helpers'
# Suite 05: health/jobs parsers (pure functions over api.md fixture lines).

setup() { setup_core; }
teardown() { teardown_core; }

@test "parse_health: EXP-001 fact schema — models[] + capabilities.image.i2i" {
  run parse_health '{"status":"ok","models":["anima"],"medium":"image","capabilities":{"kv_cache":false,"image":{"t2i":true,"i2i":true},"upscale":true}}'
  [ "$status" -eq 0 ]
  [[ "$output" == "model=anima editing=true" ]]
}

@test "parse_health: empty models[] — empty fields, rc 0" {
  run parse_health '{"status":"loading","models":[]}'
  [ "$status" -eq 0 ]
  [[ "$output" == "model= editing=" ]]
}

@test "parse_jobs_summary: status counters + last job" {
  local body='[{"id":"job_1","status":"completed"},{"id":"job_2","status":"running","progress":{"stage":"sampling","step":6,"of":8}},{"id":"job_3","status":"queued"}]'
  run parse_jobs_summary "$body"
  [ "$status" -eq 0 ]
  [[ "$output" == *"queued=1 running=1 completed=1"* ]]
  [[ "$output" == *"last=job_3:queued:-/-/-"* ]]
}

@test "parse_jobs_summary: empty queue" {
  run parse_jobs_summary '[]'
  [[ "$output" == *"queued=0 running=0 completed=0 last=-"* ]]
}

@test "parse_jobs_summary: garbage instead of JSON — degrade, do not crash" {
  run parse_jobs_summary '<html>502</html>'
  [ "$status" -eq 0 ]
  [[ "$output" == *"queued=0 running=0 completed=0"* ]]
}

@test "parse_job_status: all api.md statuses" {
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

@test "parse_job_progress: no progress — placeholders" {
  run parse_job_progress '{"status":"queued"}'
  [ "$output" = "— -/-" ]
}

@test "edit_capable: i2i=false → refuse; true → pass; unknown → pass" {
  run edit_capable '{"status":"ok","models":["anima"],"capabilities":{"image":{"t2i":true,"i2i":false}}}'
  [ "$status" -eq 1 ]
  run edit_capable '{"status":"ok","models":["klein4b"],"capabilities":{"image":{"t2i":true,"i2i":true}}}'
  [ "$status" -eq 0 ]
  run edit_capable '{"status":"ok","models":["anima"]}'
  [ "$status" -eq 0 ]
}

@test "cmd_edit: image missing — rc 1 with recipe" {
  canon_write qwen21-int8 8090 0.0.0.0 genctl-qwen21-int8
  run bash -c "cd $TEST_TMP && GENCTL_DIR=$STACK_DIR $STACK_DIR/genctl edit nope.png 'instruction'"
  [ "$status" -eq 1 ]
  [[ "$output" == *"image missing"* ]]
}

@test "cmd_edit: unsupported image — rc 1" {
  canon_write qwen21-int8 8090 0.0.0.0 genctl-qwen21-int8
  printf 'not an image at all here' >"$TEST_TMP/fake.png"
  run bash -c "cd $TEST_TMP && GENCTL_DIR=$STACK_DIR $STACK_DIR/genctl edit fake.png 'instruction'"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a supported image"* ]]
}

@test "cmd_edit: jpeg accepted — reaches the server gate" {
  canon_write qwen21-int8 8090 0.0.0.0 genctl-qwen21-int8
  printf '\xff\xd8\xff\xe0JFIF-testdata' >"$TEST_TMP/photo.jpg"
  run bash -c "cd $TEST_TMP && GENCTL_DIR=$STACK_DIR $STACK_DIR/genctl edit photo.jpg 'instruction'"
  [ "$status" -eq 1 ]
  [[ "$output" == *"server is down"* ]]
}
