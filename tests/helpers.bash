# tests/helpers.bash — the shared bats harness (a faux machine)
# Reproduces the dispatcher's env layout on temp paths; real podman and the
# machine are never touched (isolation — the AGENTS convention).
# shellcheck disable=SC2034,SC1091  # globals — for the sourced modules

setup_core() {
  TEST_TMP="$(mktemp -d "${TMPDIR:-/tmp}/genctl-test.XXXXXX")"
  export GENCTL_DATA_DIR="$TEST_TMP/data"
  export GENCTL_CANON="$TEST_TMP/canon.env"
  export GENCTL_MEMINFO="$TEST_TMP/meminfo"
  export GENCTL_UNIT_DIR="$TEST_TMP/units"
  export GENCTL_KFD_GID="991" # faux GID: tests without /dev/kfd
  export GENCTL_IMAGE="ghcr.io/lemonade-sdk/thenoise:TEST"
  STACK_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  CORE_DIR="$STACK_DIR/core"
  PROFILES_DIR="$STACK_DIR/profiles"
  DATA_DIR="$GENCTL_DATA_DIR"
  MODELS_DIR="$DATA_DIR/models"
  OUTPUT_DIR="$DATA_DIR/output"
  LOG_DIR="$DATA_DIR/logs"
  CANON_ENV="$GENCTL_CANON"
  STOP_MARKER="$DATA_DIR/.stopped"
  HF_TOKEN_FILE="$DATA_DIR/hf-token"
  ASSUME_YES=1
  # shellcheck source=../core/common.sh
  source "$CORE_DIR/common.sh"
  # shellcheck source=../core/state.sh
  source "$CORE_DIR/state.sh"
  # shellcheck source=../core/profiles.sh
  source "$CORE_DIR/profiles.sh"
  # shellcheck source=../core/container.sh
  source "$CORE_DIR/container.sh"
  # shellcheck source=../core/health.sh
  source "$CORE_DIR/health.sh"
  # shellcheck source=../core/units.sh
  source "$CORE_DIR/units.sh"
  # shellcheck source=../core/commands.sh
  source "$CORE_DIR/commands.sh"
}

teardown_core() { rm -rf "$TEST_TMP"; }

# Purpose: faux /proc/meminfo with a given MemAvailable.
#
# @param 1: integer  # KiB
write_meminfo() {
  printf 'MemTotal:  64000000 kB\nMemAvailable: %s kB\n' "$1" >"$GENCTL_MEMINFO"
}
