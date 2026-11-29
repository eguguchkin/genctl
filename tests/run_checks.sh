#!/usr/bin/env bash
# Полный внутренний гейт: shfmt (формат) + shellcheck (линт) + bats (логика).
# Запуск: tests/run_checks.sh  (конвенция AGENTS: без реального podman)

set -uo pipefail
cd "$(dirname "$0")/.."

fail=0

echo "== shfmt =="
if command -v shfmt >/dev/null; then
  shfmt -d -i 2 genctl core/*.sh tests/*.bats tests/helpers.bash || fail=1
else
  echo "shfmt not found — skipping (apt/apk install shfmt)"
fi

echo "== shellcheck =="
if command -v shellcheck >/dev/null; then
  shellcheck genctl core/*.sh tests/helpers.bash || fail=1
else
  echo "shellcheck not found — skipping"
fi

echo "== bats =="
if command -v bats >/dev/null; then
  bats tests/ || fail=1
else
  echo "bats not found — skipping (apt/apk install bats)"
fi

if [ "$fail" -eq 0 ]; then echo "ALL GREEN"; else echo "FAIL: rc $fail"; fi
exit "$fail"
