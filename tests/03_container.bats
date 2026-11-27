#!/usr/bin/env bats
load 'helpers'
# Суит 03: контейнер — рендер аргументов (чистые функции), факты thenoise.

setup() { setup_core; }
teardown() { teardown_core; }

@test "kfd_gid: env-крюк тестов работает" {
  run kfd_gid
  [ "$output" = "991" ]
}

@test "render_serve_args: @MODELS@ → /models + хост/порт/кэш контейнера" {
  run render_serve_args "--dit @MODELS@/anima/x.safetensors"
  [ "$status" -eq 0 ]
  [[ "$output" == *"--dit /models/anima/x.safetensors"* ]]
  [[ "$output" == *"--host 0.0.0.0 --port 8000 --cache-dir /cache"* ]]
  [[ "$output" != *"@MODELS@"* ]]
}

@test "container_run_args: имя/устройства/группа/порт/маунты/образ/serve" {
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

@test "container_run_args: числовой gid для rootful (поле 5)" {
  run container_run_args anima 8090 0.0.0.0 "--dit @MODELS@/x.safetensors" "--group-add 991"
  [[ "$output" == *"--group-add 991"* ]]
}

@test "gpu_group_args: rootless → keep-groups (факт EXP-001)" {
  mkdir -p "$TEST_TMP/bin"
  printf '#!/bin/sh\necho "true"\n' >"$TEST_TMP/bin/podman"
  chmod +x "$TEST_TMP/bin/podman"
  PATH="$TEST_TMP/bin:$PATH" run gpu_group_args
  [ "$output" = "--group-add keep-groups" ]
}

@test "gpu_group_args: rootful → числовой gid" {
  mkdir -p "$TEST_TMP/bin"
  printf '#!/bin/sh\ncase "$*" in *"Rootless"*) echo "false" ;; esac\n' >"$TEST_TMP/bin/podman"
  chmod +x "$TEST_TMP/bin/podman"
  PATH="$TEST_TMP/bin:$PATH" run gpu_group_args
  [ "$output" = "--group-add 991" ]
}

@test "download_cmd: entrypoint python3 + download.py + --out в модельный каталог" {
  run download_cmd "--model anima" "anima"
  [ "$status" -eq 0 ]
  [[ "$output" == *"--entrypoint /opt/thenoise/bin/python3"* ]]
  [[ "$output" == *"/opt/thenoise/scripts/download.py --model anima --out /models/anima"* ]]
  [[ "$output" == *"-v $MODELS_DIR:/models"* ]]
  [[ "$output" == *"ghcr.io/lemonade-sdk/thenoise:TEST"* ]]
  # без GPU-устройств (как compose-сервис download у thenoise)
  [[ "$output" != *"--device"* ]]
}

@test "json_escape: кавычки, backslash, перевод строки" {
  run json_escape 'a "b" \c
d'
  [ "$status" -eq 0 ]
  [[ "$output" == 'a \"b\" \\c\nd' ]]
}
