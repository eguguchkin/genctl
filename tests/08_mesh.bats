#!/usr/bin/env bats
load 'helpers'
# Суит 08: mesh-медиум — гейты gen/edit и команда mesh (SPEC §4/§6: одна
# модель за раз; mesh-профиль — обычный профиль, gen/edit на нём отказывают
# с рецептом, вместо gen — genctl mesh <картинка>).

setup() { setup_core; }
teardown() { teardown_core; }

mesh_canon() { canon_write hunyuan3d21 8090 0.0.0.0 genctl-hunyuan3d21; }

@test "cmd_gen на mesh-профиле: отказ с рецептом до health-проверки" {
  mesh_canon
  run cmd_gen "тест"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl mesh"* ]]
  [[ "$output" == *"hunyuan3d21"* ]]
}

@test "cmd_edit на mesh-профиле: отказ с рецептом" {
  mesh_canon
  local img="$TEST_TMP/fake.png"
  printf '\x89PNG\r\n\x1a\n' >"$img"
  run cmd_edit "$img" "сделай красиво"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl mesh"* ]]
}

@test "cmd_gen на image-профиле: гейт медиума молчит (идёт дальше — сервер не жив)" {
  canon_write anima 8090 0.0.0.0 genctl-anima
  run cmd_gen "тест"
  [ "$status" -eq 1 ]
  [[ "$output" == *"сервер не жив"* ]]
}

@test "cmd_mesh на image-профиле: отказ с рецептом genctl start hunyuan3d21" {
  canon_write anima 8090 0.0.0.0 genctl-anima
  local img="$TEST_TMP/in.png"
  printf '\x89PNG\r\n\x1a\n' >"$img"
  run cmd_mesh "$img"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl start hunyuan3d21"* ]]
}

@test "cmd_mesh без канона: отказ с рецептом" {
  local img="$TEST_TMP/in.png"
  printf '\x89PNG\r\n\x1a\n' >"$img"
  run cmd_mesh "$img"
  [ "$status" -eq 1 ]
  [[ "$output" == *"genctl start hunyuan3d21"* ]]
}

@test "cmd_mesh: --format мусор → die на разборе флагов" {
  run cmd_mesh /tmp/any.png --format ply
  [ "$status" -eq 1 ]
  [[ "$output" == *"glb|obj|stl"* ]]
}

@test "cmd_mesh без картинки: usage" {
  run cmd_mesh
  [ "$status" -eq 1 ]
  [[ "$output" == *"использование: genctl mesh"* ]]
}
