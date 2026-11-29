#!/usr/bin/env bats
load 'helpers'
# Suite 08: mesh medium — gen/edit gates and the mesh command (SPEC §4/§6:
# one model at a time; a mesh profile is a regular profile, gen/edit refuse
# on it with a recipe; instead of gen — genctl mesh <image>).

setup() { setup_core; }
teardown() { teardown_core; }

mesh_canon() { canon_write hunyuan3d21 8090 0.0.0.0 genctl-hunyuan3d21; }

@test "cmd_gen on mesh profile: refuses with recipe before the health check" {
  mesh_canon
  run cmd_gen "test"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl mesh"* ]]
  [[ "$output" == *"hunyuan3d21"* ]]
}

@test "cmd_edit on mesh profile: refuses with recipe" {
  mesh_canon
  local img="$TEST_TMP/fake.png"
  printf '\x89PNG\r\n\x1a\n' >"$img"
  run cmd_edit "$img" "make it pretty"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl mesh"* ]]
}

@test "cmd_gen on image profile: medium gate is silent (continues — server is down)" {
  canon_write anima 8090 0.0.0.0 genctl-anima
  run cmd_gen "test"
  [ "$status" -eq 1 ]
  [[ "$output" == *"server is down"* ]]
}

@test "cmd_mesh on image profile: refuses with recipe genctl start hunyuan3d21" {
  canon_write anima 8090 0.0.0.0 genctl-anima
  local img="$TEST_TMP/in.png"
  printf '\x89PNG\r\n\x1a\n' >"$img"
  run cmd_mesh "$img"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl start hunyuan3d21"* ]]
}

@test "cmd_mesh without canon: refuses with recipe" {
  local img="$TEST_TMP/in.png"
  printf '\x89PNG\r\n\x1a\n' >"$img"
  run cmd_mesh "$img"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl start hunyuan3d21"* ]]
}

@test "cmd_mesh: --format garbage → die at flag parsing" {
  run cmd_mesh /tmp/any.png --format ply
  [ "$status" -eq 1 ]
  [[ "$output" == *"glb|obj|stl"* ]]
}

@test "cmd_mesh without image: usage" {
  run cmd_mesh
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: genctl mesh"* ]]
}
