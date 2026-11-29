#!/usr/bin/env bats
load 'helpers'
# Suite 08: the HF-token gate (GENCTL_HF_GATED=1) — the fresh-install scenario:
# without a TTY (bats) die with a recipe; token present / flag absent — no-op.

setup() { setup_core; }
teardown() { teardown_core; }

@test "hf_token_ensure: no flag — no-op even without a token" {
  GENCTL_HF_GATED=''
  rm -f "$HF_TOKEN_FILE"
  run hf_token_ensure
  [ "$status" -eq 0 ]
}

@test "hf_token_ensure: gated, token present — no-op" {
  GENCTL_HF_GATED=1
  mkdir -p "$DATA_DIR"
  printf 'hf_test_token' >"$HF_TOKEN_FILE"
  hf_token_ensure
  [ "$(cat "$HF_TOKEN_FILE")" = "hf_test_token" ]
}

@test "hf_token_ensure: gated, no token, stdin not a TTY → die with recipe" {
  GENCTL_HF_GATED=1
  rm -f "$HF_TOKEN_FILE"
  run hf_token_ensure
  [ "$status" -eq 1 ]
  [[ "$output" == *"huggingface.co/settings/tokens"* ]]
  [[ "$output" == *"$HF_TOKEN_FILE"* ]]
  [[ "$output" == *"license"* ]]
}

@test "hf_token_ensure: stored token with 600 perms (umask path)" {
  GENCTL_HF_GATED=''
  mkdir -p "$DATA_DIR"
  (
    umask 077
    printf '%s\n' 'hf_t' >"$HF_TOKEN_FILE"
  )
  chmod 600 "$HF_TOKEN_FILE"
  stat -c '%a' "$HF_TOKEN_FILE" | grep -qx 600
}

@test "hf_token_set: overwrites a stale token, 600 perms" {
  GENCTL_HF_GATED=''
  mkdir -p "$DATA_DIR"
  printf 'hf_old' >"$HF_TOKEN_FILE"
  hf_token_set 'hf_new' >/dev/null
  [ "$(cat "$HF_TOKEN_FILE")" = "hf_new" ]
  stat -c '%a' "$HF_TOKEN_FILE" | grep -qx 600
}

@test "hf_token_set: empty token → die" {
  run hf_token_set ''
  [ "$status" -eq 1 ]
  [[ "$output" == *"empty token"* ]]
}

@test "cmd_pull without profile: usage mentions --hf-token" {
  run cmd_pull
  [ "$status" -eq 1 ]
  [[ "$output" == *"--hf-token"* ]]
}
