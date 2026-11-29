#!/usr/bin/env bats
load 'helpers'
# Suite 09: video medium — profiles (wan22/wan22-14b/ltx25), medium gates,
# the video command (SPEC §4/§6: gen/edit refuse on a video profile with a recipe).

setup() { setup_core; }
teardown() { teardown_core; }

video_canon() { canon_write wan22 8090 0.0.0.0 genctl-wan22; }

@test "profile_load wan22: video medium, smoke minimums" {
  profile_load wan22
  [ "$GENCTL_MEDIUM" = "video" ]
  [[ "$GENCTL_SERVE_ARGS" == *"fastwan2.2_ti2v-5b_int8_convrot"* ]]
  [ "$GENCTL_SMOKE_FRAMES" = "5" ]
  [ "$GENCTL_SMOKE_SIZE" = "704x480" ]
}

@test "profile_load wan22-14b: two experts (--dit + --dit-low)" {
  profile_load wan22-14b
  [ "$GENCTL_MEDIUM" = "video" ]
  [[ "$GENCTL_SERVE_ARGS" == *"--dit-low"*"low_noise_14B"* ]]
  [[ "$GENCTL_DOWNLOAD_ARGS" == *"wan22-14b"* ]]
}

@test "profile_load ltx25: audio VAE and upscaler in serve" {
  profile_load ltx25
  [ "$GENCTL_MEDIUM" = "video" ]
  [[ "$GENCTL_SERVE_ARGS" == *"--audio-vae"* ]]
  [[ "$GENCTL_SERVE_ARGS" == *"--spatial-upscaler"* ]]
}

@test "cmd_gen on video profile: refuses with recipe genctl video" {
  video_canon
  run cmd_gen "test"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl video"* ]]
}

@test "cmd_mesh on video profile: refuses with recipe genctl start hunyuan3d21" {
  video_canon
  local img="$TEST_TMP/in.png"
  printf '\x89PNG' >"$img"
  run cmd_mesh "$img"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl start hunyuan3d21"* ]]
}

@test "cmd_video on image profile: refuses with recipe" {
  canon_write anima 8090 0.0.0.0 genctl-anima
  run cmd_video "test"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl start wan22"* ]]
}

@test "cmd_video on mesh profile: refuses" {
  canon_write hunyuan3d21 8090 0.0.0.0 genctl-hunyuan3d21
  run cmd_video "test"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not video"* ]]
}

@test "cmd_video without canon: refuses with recipe" {
  run cmd_video "test"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl start wan22"* ]]
}

@test "cmd_video: --format garbage → die" {
  run cmd_video "test" --format avi
  [ "$status" -eq 1 ]
  [[ "$output" == *"mp4|webm"* ]]
}

@test "cmd_video without prompt: usage" {
  run cmd_video
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: genctl video"* ]]
}

@test "profile_load wan22: turbo recipe in the profile (a live fact)" {
  profile_load wan22
  [ "$GENCTL_VIDEO_STEPS" = "4" ]
  [ "$GENCTL_VIDEO_GUIDANCE" = "1.0" ]
  [ "$GENCTL_SMOKE_GUIDANCE" = "1.0" ]
}

@test "cmd_video: --guidance garbage → die" {
  run cmd_video "test" --guidance abc
  [ "$status" -eq 1 ]
  [[ "$output" == *"--guidance"* ]]
}

@test "profile_load klein4b-int8: image medium, edit model" {
  profile_load klein4b-int8
  [ "$GENCTL_MEDIUM" = "image" ]
  [[ "$GENCTL_SERVE_ARGS" == *"--dit"*"klein-4b-int8-convrot"* ]]
  [[ "$GENCTL_DOWNLOAD_ARGS" == *"--variant 4b"* ]]
}
