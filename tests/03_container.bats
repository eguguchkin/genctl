#!/usr/bin/env bats
load 'helpers'
# Suite 03: container — argument rendering (pure functions), thenoise facts.

setup() { setup_core; }
teardown() { teardown_core; }

@test "kfd_gid: test env hook works" {
  run kfd_gid
  [ "$output" = "991" ]
}

@test "render_serve_args: @MODELS@ → /models + host/port/container cache" {
  run render_serve_args "--dit @MODELS@/anima/x.safetensors"
  [ "$status" -eq 0 ]
  [[ "$output" == *"--dit /models/anima/x.safetensors"* ]]
  [[ "$output" == *"--host 0.0.0.0 --port 8000 --cache-dir /cache"* ]]
  [[ "$output" != *"@MODELS@"* ]]
}

@test "container_run_args: name/devices/group/ports/mounts/image/serve" {
  run container_run_args anima 8090 0.0.0.0 "--dit @MODELS@/x.safetensors" "--group-add keep-groups"
  [ "$status" -eq 0 ]
  [[ "$output" == *"-d --name genctl-anima"* ]]
  [[ "$output" == *"--device /dev/kfd --device /dev/dri"* ]]
  [[ "$output" == *"--group-add keep-groups"* ]]
  [[ "$output" == *"--security-opt seccomp=unconfined --ipc=host"* ]]
  [[ "$output" == *"-v $MODELS_DIR:/models"* ]]
  [[ "$output" == *"-v genctl-cache:/cache"* ]]
  [[ "$output" == *"-v $OUTPUT_DIR:/output"* ]]
  [[ "$output" == *"-p 0.0.0.0:8090:8000"* ]]
  [[ "$output" == *"ghcr.io/lemonade-sdk/thenoise:TEST serve"* ]]
}

@test "container_run_args: numeric gid for rootful (field 5)" {
  run container_run_args anima 8090 0.0.0.0 "--dit @MODELS@/x.safetensors" "--group-add 991"
  [[ "$output" == *"--group-add 991"* ]]
}

@test "gpu_group_args: rootless → keep-groups (EXP-001 fact)" {
  mkdir -p "$TEST_TMP/bin"
  printf '#!/bin/sh\necho "true"\n' >"$TEST_TMP/bin/podman"
  chmod +x "$TEST_TMP/bin/podman"
  PATH="$TEST_TMP/bin:$PATH" run gpu_group_args
  [ "$output" = "--group-add keep-groups" ]
}

@test "gpu_group_args: rootful → numeric gid" {
  mkdir -p "$TEST_TMP/bin"
  printf '#!/bin/sh\ncase "$*" in *"Rootless"*) echo "false" ;; esac\n' >"$TEST_TMP/bin/podman"
  chmod +x "$TEST_TMP/bin/podman"
  PATH="$TEST_TMP/bin:$PATH" run gpu_group_args
  [ "$output" = "--group-add 991" ]
}

@test "download_cmd: entrypoint python3 + download.py + --out into the model dir" {
  run download_cmd "--model anima" "anima"
  [ "$status" -eq 0 ]
  [[ "$output" == *"--entrypoint /opt/thenoise/bin/python3"* ]]
  [[ "$output" == *"/opt/thenoise/scripts/download.py --model anima --out /models/anima"* ]]
  [[ "$output" == *"-v $MODELS_DIR:/models"* ]]
  [[ "$output" == *"ghcr.io/lemonade-sdk/thenoise:TEST"* ]]
  # without GPU devices (like thenoise's compose download service)
  [[ "$output" != *"--device"* ]]
}

@test "json_escape: quotes, backslash, newline" {
  run json_escape 'a "b" \c
d'
  [ "$status" -eq 0 ]
  [[ "$output" == 'a \"b\" \\c\nd' ]]
}

@test "download_cmd: env-file substituted when token present" {
  mkdir -p "$DATA_DIR" && printf 'hf_test' >"$DATA_DIR/hf-token"
  GENCTL_HF_ENV_FILE="$TEST_TMP/hf.env"
  run download_cmd "--model anima" "anima"
  [[ "$output" == *"--env-file $TEST_TMP/hf.env"* ]]
  [[ "$output" != *"huggingface/token"* ]]
}

@test "download_cmd: no token — no env-file" {
  GENCTL_HF_ENV_FILE=""
  run download_cmd "--model anima" "anima"
  [[ "$output" != *"--env-file"* ]]
}

@test "download_cmd: GENCTL_DOWNLOAD_CMD override (flux3) — macros expanded" {
  mkdir -p "$DATA_DIR" && printf 'hf_test' >"$DATA_DIR/hf-token"
  GENCTL_HF_ENV_FILE="$TEST_TMP/hf.env"
  GENCTL_DOWNLOAD_CMD='--rm --entrypoint /opt/thenoise/bin/python3 -v @MODELS@:/models @ENVFILE@ @SCRIPT@ IMG /opt/hf-fetch.py repo /models/klein3 a.safetensors'
  run download_cmd "" "klein3"
  [ "$status" -eq 0 ]
  [[ "$output" == *"-v $MODELS_DIR:/models"* ]]
  [[ "$output" == *"--env-file $TEST_TMP/hf.env"* ]]
  [[ "$output" == *"-v $CORE_DIR/tpl/hf-fetch.py:/opt/hf-fetch.py:ro"* ]]
  [[ "$output" == *"/models/klein3 a.safetensors"* ]]
  [[ "$output" != *"@MODELS@"* ]]
  [[ "$output" != *"@ENVFILE@"* ]]
  [[ "$output" != *"@SCRIPT@"* ]]
}

@test "EXP-003 profiles: fibo2/krea2/mageflow/flux3 load with doc paths" {
  profile_load fibo2-int8
  [[ "$GENCTL_SERVE_ARGS" == *"fibo2_edit_turbo_int8_convrot.safetensors"* ]]
  [[ "$GENCTL_SERVE_ARGS" == *"fibo2/vae/flux2-vae.safetensors"* ]]
  profile_load krea2-int8
  [[ "$GENCTL_SERVE_ARGS" == *"krea2_turbo_int8_convrot.safetensors"* ]]
  [[ "$GENCTL_SERVE_ARGS" == *"krea2/text_encoders/qwen3vl_4b_bf16.safetensors"* ]]
  profile_load mageflow-int8
  [[ "$GENCTL_SERVE_ARGS" == *"mage_flow_turbo_int8_convrot.safetensors"* ]]
  [[ "$GENCTL_SERVE_ARGS" == *"mage_flow/vae/mage_flow_vae_bf16.safetensors"* ]]
  profile_load flux3-int8
  [[ "$GENCTL_SERVE_ARGS" == *"klein3/flux3-image-klein-int8-convrot.safetensors"* ]]
  [[ "$GENCTL_DOWNLOAD_CMD" == *"diffusion_models/flux3-image-klein-int8-convrot.safetensors"* ]]
  [ "$GENCTL_RAM_GATE_GIB" = 15 ]
  [ -f "$CORE_DIR/tpl/hf-fetch.py" ]
}
