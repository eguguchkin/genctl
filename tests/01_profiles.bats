#!/usr/bin/env bats
load 'helpers'
# Суит 01: реестр профилей — список, загрузка, обязательные поля.
# NOTE: bats `run` = subshell — глобалы загрузки проверяем ПРЯМЫМ вызовом.

setup() { setup_core; }
teardown() { teardown_core; }

@test "profile_list: оба профиля v1 на месте" {
  run profile_list
  [ "$status" -eq 0 ]
  [[ "$output" == *"anima"* ]]
  [[ "$output" == *"qwen21-int8"* ]]
}

@test "profile_load: anima — поля читаются, пути с split_files" {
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

@test "profile_load: неизвестный профиль — rc 1 со списком" {
  run profile_load nope
  [ "$status" -eq 1 ]
  [[ "$output$stderr" == *"неизвестный профиль"* ]]
  [[ "$output$stderr" == *"anima"* ]]
}

@test "profile_load: обязательное поле не задано — rc 1" {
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

@test "profile_load: нецелый RAM-гейт — rc 1" {
  mkdir -p "$TEST_TMP/profiles"
  cat >"$TEST_TMP/profiles/bad.sh" <<'EOF'
GENCTL_PROFILE_ID=bad
GENCTL_PROFILE_DESC=x
GENCTL_MODEL_GB=6
GENCTL_RAM_GATE_GIB=много
GENCTL_MODEL_DIR=x
GENCTL_CHECK_FILE=x
GENCTL_DOWNLOAD_ARGS=x
GENCTL_SERVE_ARGS=x
EOF
  PROFILES_DIR="$TEST_TMP/profiles"
  run profile_load bad
  [ "$status" -eq 1 ]
  [[ "$output$stderr" == *"не целое"* ]]
}

@test "ram_gate_check: свободно меньше гейта — rc 1 с рецептом" {
  write_meminfo $((8 * 1048576)) # 8 GiB свободно
  run ram_gate_check 10
  [ "$status" -eq 1 ]
  [[ "$output" == *"RAM-гейт"* ]]
  [[ "$output" == *"Освободи"* ]]
}

@test "ram_gate_check: свободно больше гейта — проходит" {
  write_meminfo $((12 * 1048576)) # 12 GiB свободно
  run ram_gate_check 10
  [ "$status" -eq 0 ]
}

@test "ram_available_gib: дробное отбрасывается вниз (консервативно)" {
  write_meminfo $((10 * 1048576 + 500000)) # 10.48 GiB
  run ram_available_gib
  [ "$output" = "10" ]
}

@test "cmd_profiles: таблица со всеми профилями и заголовком" {
  run cmd_profiles
  [ "$status" -eq 0 ]
  [[ "$output" == *"ПРОФИЛЬ"*"ВЕСА"*"RAM-ГЕЙТ"*"ОПИСАНИЕ"* ]]
  for p in anima qwen21-int8 fibo2-int8 krea2-int8 mageflow-int8 flux3-int8 hunyuan3d21 wan22 wan22-14b ltx25 klein4b-int8; do
    [[ "$output" == *"$p"* ]]
  done
  [[ "$output" == *"GB"*"GiB"* ]]
}

@test "cmd_profiles: битый профиль не валит список" {
  echo 'GENCTL_PROFILE_ID=кривой' >"$PROFILES_DIR/broken.sh"
  run cmd_profiles
  rm -f "$PROFILES_DIR/broken.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"битый профиль"*"broken"* ]]
  [[ "$output" == *"anima"* ]]
}

@test "profile_load hunyuan3d21: mesh-медиум и поля" {
  # ПРЯМОЙ вызов: run = subshell, глобалы не вернутся
  profile_load hunyuan3d21
  [ "$GENCTL_MEDIUM" = "mesh" ]
  [ "$GENCTL_DOWNLOAD_ARGS" = "--model hunyuan3d21" ]
  [[ "$GENCTL_SERVE_ARGS" == *"hunyuan_3d_v2.1.safetensors"* ]]
  [ "$GENCTL_CHECK_FILE" = "hunyuan3d-2.1/hunyuan_3d_v2.1.safetensors" ]
}

@test "profile_load: GENCTL_MEDIUM мусор → die" {
  printf 'GENCTL_PROFILE_ID=badmed\nGENCTL_PROFILE_DESC=d\nGENCTL_MODEL_GB=1\nGENCTL_RAM_GATE_GIB=1\nGENCTL_MODEL_DIR=m\nGENCTL_CHECK_FILE=c\nGENCTL_DOWNLOAD_ARGS="--model x"\nGENCTL_SERVE_ARGS="--dit m"\nGENCTL_MEDIUM=audio\n' >"$PROFILES_DIR/badmed.sh"
  run profile_load badmed
  rm -f "$PROFILES_DIR/badmed.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"GENCTL_MEDIUM"* ]]
}

@test "profile_load: GENCTL_MEDIUM не задан → дефолт image" {
  profile_load anima
  [ "$GENCTL_MEDIUM" = "image" ]
}
