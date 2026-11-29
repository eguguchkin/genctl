#!/usr/bin/env bats
load 'helpers'
# Suite 02: state — canon, explicit-stop marker, weights.

setup() { setup_core; }
teardown() { teardown_core; }

@test "canon: write/read all fields" {
  canon_write anima 8090 0.0.0.0 genctl-anima
  [ "$(canon_get GENCTL_PROFILE)" = "anima" ]
  [ "$(canon_get GENCTL_PORT)" = "8090" ]
  [ "$(canon_get GENCTL_BIND)" = "0.0.0.0" ]
  [ "$(canon_get GENCTL_CONTAINER)" = "genctl-anima" ]
}

@test "canon: no file — empty, rc 0" {
  run canon_get GENCTL_PROFILE
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "canon: full overwrite (second start replaces the first)" {
  canon_write anima 8090 0.0.0.0 genctl-anima
  canon_write qwen21-int8 8090 0.0.0.0 genctl-qwen21-int8
  [ "$(canon_get GENCTL_PROFILE)" = "qwen21-int8" ]
  ! grep -q anima "$CANON_ENV"
}

@test "explicit-stop marker: touch → exists → remove" {
  ! marker_exists
  marker_touch
  marker_exists
  marker_remove
  ! marker_exists
}

@test "host_check_file: path = models/<CHECK_FILE>" {
  run host_check_file "anima/split_files/x.safetensors"
  [ "$output" = "$MODELS_DIR/anima/split_files/x.safetensors" ]
}

@test "weights_present: file exists and non-empty → 0; missing → 1" {
  local f
  f="$MODELS_DIR/anima/split_files/diffusion_models/anima-turbo-v1.0.safetensors"
  mkdir -p "$(dirname "$f")"
  ! weights_present "anima/split_files/diffusion_models/anima-turbo-v1.0.safetensors"
  printf 'weights' >"$f"
  weights_present "anima/split_files/diffusion_models/anima-turbo-v1.0.safetensors"
}

@test "weights_present: empty file (created by :>) — does not count" {
  local f
  f="$MODELS_DIR/anima/x.safetensors"
  mkdir -p "$(dirname "$f")"
  : >"$f"
  ! weights_present "anima/x.safetensors"
}
