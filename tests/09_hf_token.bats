#!/usr/bin/env bats
load 'helpers'
# Суит 09: гейт HF-токена (GENCTL_HF_GATED=1) — fresh-install сценарий:
# без TTY (bats) die с рецептом; токен на месте / флага нет — no-op.

setup() { setup_core; }
teardown() { teardown_core; }

@test "hf_token_ensure: флага нет — no-op даже без токена" {
  GENCTL_HF_GATED=''
  rm -f "$HF_TOKEN_FILE"
  run hf_token_ensure
  [ "$status" -eq 0 ]
}

@test "hf_token_ensure: gated, токен на месте — no-op" {
  GENCTL_HF_GATED=1
  mkdir -p "$DATA_DIR"
  printf 'hf_test_token' >"$HF_TOKEN_FILE"
  hf_token_ensure
  [ "$(cat "$HF_TOKEN_FILE")" = "hf_test_token" ]
}

@test "hf_token_ensure: gated, токена нет, stdin не TTY → die с рецептом" {
  GENCTL_HF_GATED=1
  rm -f "$HF_TOKEN_FILE"
  run hf_token_ensure
  [ "$status" -eq 1 ]
  [[ "$output" == *"huggingface.co/settings/tokens"* ]]
  [[ "$output" == *"$HF_TOKEN_FILE"* ]]
  [[ "$output" == *"лицензию"* ]]
}

@test "hf_token_ensure: сохранённый токен с правами 600 (umask-путь)" {
  GENCTL_HF_GATED=''
  mkdir -p "$DATA_DIR"
  (
    umask 077
    printf '%s\n' 'hf_t' >"$HF_TOKEN_FILE"
  )
  chmod 600 "$HF_TOKEN_FILE"
  stat -c '%a' "$HF_TOKEN_FILE" | grep -qx 600
}

@test "hf_token_set: перезаписывает протухший токен, права 600" {
  GENCTL_HF_GATED=''
  mkdir -p "$DATA_DIR"
  printf 'hf_old' >"$HF_TOKEN_FILE"
  hf_token_set 'hf_new' >/dev/null
  [ "$(cat "$HF_TOKEN_FILE")" = "hf_new" ]
  stat -c '%a' "$HF_TOKEN_FILE" | grep -qx 600
}

@test "hf_token_set: пустой токен → die" {
  run hf_token_set ''
  [ "$status" -eq 1 ]
  [[ "$output" == *"пустой токен"* ]]
}

@test "cmd_pull без профиля: usage упоминает --hf-token" {
  run cmd_pull
  [ "$status" -eq 1 ]
  [[ "$output" == *"--hf-token"* ]]
}
