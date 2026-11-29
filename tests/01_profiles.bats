#!/usr/bin/env bats
load 'helpers'
# Suite 01: profile registry — list, load, required fields.
# NOTE: bats `run` = a subshell — load globals are checked by DIRECT calls.

setup() { setup_core; }
teardown() { teardown_core; }

@test "profile_list: both v1 profiles present" {
  run profile_list
  [ "$status" -eq 0 ]
  [[ "$output" == *"anima"* ]]
  [[ "$output" == *"qwen21-int8"* ]]
}

@test "profile_load: anima — fields read, split_files paths" {
  profile_load anima
  [ "$GENCTL_PROFILE_ID" = "anima" ]
  [ "$GENCTL_MODEL_GB" = "6" ]
  [ "$GENCTL_RAM_GATE_GIB" = "10" ]
  [[ "$GENCTL_SERVE_ARGS" == *"@MODELS@/anima/split_files/diffusion_models/anima-turbo-v1.0.safetensors"* ]]
}

@test "profile_load: qwen21-int8 — INT8 DiT + int8 text encoder" {
  profile_load qwen21-int8
  [[ "$GENCTL_SERVE_ARGS" == *"qwen_image_2.1_turbo_int8_convrot.safetensors"* ]]
  [[ "$GENCTL_SERVE_ARGS" == *"qwen3vl_8b_int8_convrot.safetensors"* ]]
  [[ "$GENCTL_DOWNLOAD_ARGS" == *"--int8-convrot"* ]]
  [[ "$GENCTL_MODEL_DIR" == "qwen_image21" ]]
}

@test "profile_load: unknown profile — rc 1 with list" {
  run profile_load nope
  [ "$status" -eq 1 ]
  [[ "$output$stderr" == *"unknown profile"* ]]
  [[ "$output$stderr" == *"anima"* ]]
}

@test "profile_load: missing required field — rc 1" {
  mkdir -p "$TEST_TMP/profiles"
  cat >"$TEST_TMP/profiles/bad.sh" <<'EOF'
GENCTL_PROFILE_ID=bad
GENCTL_PROFILE_DESC=x
GENCTL_RAM_GATE_GIB=10
GENCTL_MODEL_DIR=x
GENCTL_CHECK_FILE=x
GENCTL_DOWNLOAD_ARGS=x
GENCTL_SERVE_ARGS=x
EOF
  PROFILES_DIR="$TEST_TMP/profiles"
  run profile_load bad
  [ "$status" -eq 1 ]
  [[ "$output" == *"GENCTL_MODEL_GB"* ]]
}

@test "profile_load: non-integer RAM gate — rc 1" {
  mkdir -p "$TEST_TMP/profiles"
  cat >"$TEST_TMP/profiles/bad.sh" <<'EOF'
GENCTL_PROFILE_ID=bad
GENCTL_PROFILE_DESC=x
GENCTL_MODEL_GB=6
GENCTL_RAM_GATE_GIB=lots
GENCTL_MODEL_DIR=x
GENCTL_CHECK_FILE=x
GENCTL_DOWNLOAD_ARGS=x
GENCTL_SERVE_ARGS=x
EOF
  PROFILES_DIR="$TEST_TMP/profiles"
  run profile_load bad
  [ "$status" -eq 1 ]
  [[ "$output$stderr" == *"is not an integer"* ]]
}

@test "ram_gate_check: free below gate — rc 1 with recipe" {
  write_meminfo $((8 * 1048576)) # 8 GiB free
  run ram_gate_check 10
  [ "$status" -eq 1 ]
  [[ "$output" == *"RAM gate"* ]]
  [[ "$output" == *"Free up RAM"* ]]
}

@test "ram_gate_check: free above gate — passes" {
  write_meminfo $((12 * 1048576)) # 12 GiB free
  run ram_gate_check 10
  [ "$status" -eq 0 ]
}

@test "ram_available_gib: fractional is floored (conservative)" {
  write_meminfo $((10 * 1048576 + 500000)) # 10.48 GiB
  run ram_available_gib
  [ "$output" = "10" ]
}

@test "cmd_profiles: table with all profiles and header" {
  run cmd_profiles
  [ "$status" -eq 0 ]
  [[ "$output" == *"PROFILE"*"WEIGHTS"*"RAM GATE"*"DESCRIPTION"* ]]
  for p in anima qwen21-int8 fibo2-int8 krea2-int8 mageflow-int8 mageflow-edit-int8 flux3-int8 hunyuan3d21 wan22 wan22-14b ltx25 klein4b-int8; do
    [[ "$output" == *"$p"* ]]
  done
  [[ "$output" == *"GB"*"GiB"* ]]
}

@test "cmd_profiles: broken profile does not kill the list" {
  echo 'GENCTL_PROFILE_ID=bent' >"$PROFILES_DIR/broken.sh"
  run cmd_profiles
  rm -f "$PROFILES_DIR/broken.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"broken profile"*"broken"* ]]
  [[ "$output" == *"anima"* ]]
}

@test "profile_load hunyuan3d21: mesh medium and fields" {
  # DIRECT call: run = a subshell, globals will not come back
  profile_load hunyuan3d21
  [ "$GENCTL_MEDIUM" = "mesh" ]
  [ "$GENCTL_DOWNLOAD_ARGS" = "--model hunyuan3d21" ]
  [[ "$GENCTL_SERVE_ARGS" == *"hunyuan_3d_v2.1.safetensors"* ]]
  [ "$GENCTL_CHECK_FILE" = "hunyuan3d-2.1/hunyuan_3d_v2.1.safetensors" ]
}

@test "profile_load mageflow-edit-int8: edit DiT served, shared mage_flow dir" {
  # DIRECT call: run = a subshell, globals will not come back
  profile_load mageflow-edit-int8
  [ "$GENCTL_MEDIUM" = "image" ]
  [ "$GENCTL_DOWNLOAD_ARGS" = "--model mage-flow --int8-convrot --edit-only" ]
  [[ "$GENCTL_SERVE_ARGS" == *"mage_flow_edit_turbo_int8_convrot.safetensors"* ]]
  [ "$GENCTL_CHECK_FILE" = "mage_flow/diffusion_models/mage_flow_edit_turbo_int8_convrot.safetensors" ]
  [ "$GENCTL_RAM_GATE_GIB" -eq 23 ]
}

@test "profile_load: GENCTL_MEDIUM garbage → die" {
  printf 'GENCTL_PROFILE_ID=badmed\nGENCTL_PROFILE_DESC=d\nGENCTL_MODEL_GB=1\nGENCTL_RAM_GATE_GIB=1\nGENCTL_MODEL_DIR=m\nGENCTL_CHECK_FILE=c\nGENCTL_DOWNLOAD_ARGS="--model x"\nGENCTL_SERVE_ARGS="--dit m"\nGENCTL_MEDIUM=audio\n' >"$PROFILES_DIR/badmed.sh"
  run profile_load badmed
  rm -f "$PROFILES_DIR/badmed.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"GENCTL_MEDIUM"* ]]
}

@test "profile_load: GENCTL_MEDIUM unset → default image" {
  profile_load anima
  [ "$GENCTL_MEDIUM" = "image" ]
}
