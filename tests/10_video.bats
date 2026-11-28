#!/usr/bin/env bats
load 'helpers'
# Суит 10: видео-медиум — профили (wan22/wan22-14b/ltx25), гейты медиумов,
# команда video (SPEC §4/§6: gen/edit на видео-профиле отказывают с рецептом).

setup() { setup_core; }
teardown() { teardown_core; }

video_canon() { canon_write wan22 8090 0.0.0.0 genctl-wan22; }

@test "profile_load wan22: video-медиум, смоук-минимумы" {
  profile_load wan22
  [ "$GENCTL_MEDIUM" = "video" ]
  [[ "$GENCTL_SERVE_ARGS" == *"fastwan2.2_ti2v-5b_int8_convrot"* ]]
  [ "$GENCTL_SMOKE_FRAMES" = "5" ]
  [ "$GENCTL_SMOKE_SIZE" = "704x480" ]
}

@test "profile_load wan22-14b: два эксперта (--dit + --dit-low)" {
  profile_load wan22-14b
  [ "$GENCTL_MEDIUM" = "video" ]
  [[ "$GENCTL_SERVE_ARGS" == *"--dit-low"*"low_noise_14B"* ]]
  [[ "$GENCTL_DOWNLOAD_ARGS" == *"wan22-14b"* ]]
}

@test "profile_load ltx25: аудио-VAE и апскейлер в serve" {
  profile_load ltx25
  [ "$GENCTL_MEDIUM" = "video" ]
  [[ "$GENCTL_SERVE_ARGS" == *"--audio-vae"* ]]
  [[ "$GENCTL_SERVE_ARGS" == *"--spatial-upscaler"* ]]
}

@test "cmd_gen на video-профиле: отказ с рецептом genctl video" {
  video_canon
  run cmd_gen "тест"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl video"* ]]
}

@test "cmd_mesh на video-профиле: отказ с рецептом genctl start hunyuan3d21" {
  video_canon
  local img="$TEST_TMP/in.png"
  printf '\x89PNG' >"$img"
  run cmd_mesh "$img"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl start hunyuan3d21"* ]]
}

@test "cmd_video на image-профиле: отказ с рецептом" {
  canon_write anima 8090 0.0.0.0 genctl-anima
  run cmd_video "тест"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl start wan22"* ]]
}

@test "cmd_video на mesh-профиле: отказ" {
  canon_write hunyuan3d21 8090 0.0.0.0 genctl-hunyuan3d21
  run cmd_video "тест"
  [ "$status" -eq 1 ]
  [[ "$output" == *"не видео"* ]]
}

@test "cmd_video без канона: отказ с рецептом" {
  run cmd_video "тест"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl start wan22"* ]]
}

@test "cmd_video: --format мусор → die" {
  run cmd_video "тест" --format avi
  [ "$status" -eq 1 ]
  [[ "$output" == *"mp4|webm"* ]]
}

@test "cmd_video без промпта: usage" {
  run cmd_video
  [ "$status" -eq 1 ]
  [[ "$output" == *"использование: genctl video"* ]]
}

@test "profile_load wan22: turbo-рецепт в профиле (EXP-V1)" {
  profile_load wan22
  [ "$GENCTL_VIDEO_STEPS" = "4" ]
  [ "$GENCTL_VIDEO_GUIDANCE" = "1.0" ]
  [ "$GENCTL_SMOKE_GUIDANCE" = "1.0" ]
}

@test "cmd_video: --guidance мусор → die" {
  run cmd_video "тест" --guidance abc
  [ "$status" -eq 1 ]
  [[ "$output" == *"--guidance"* ]]
}

@test "profile_load klein4b-int8: image-медиум, edit-модель" {
  profile_load klein4b-int8
  [ "$GENCTL_MEDIUM" = "image" ]
  [[ "$GENCTL_SERVE_ARGS" == *"--dit"*"klein-4b-int8-convrot"* ]]
  [[ "$GENCTL_DOWNLOAD_ARGS" == *"--variant 4b"* ]]
}
