# shellcheck shell=bash
# ── profile registry: a profiles/<id>.sh file with GENCTL_* variables (SPEC §4) ─

# Purpose: list the available profiles — the profiles/ directory (one file =
#   one profile; a new field = a new variable, no positional shifts).
#
# @stdout string     # ids separated by spaces (lexicographic)
# @returns integer
profile_list() {
  local f id out=""
  for f in "$PROFILES_DIR"/*.sh; do
    [ -e "$f" ] || continue
    id=$(basename "$f" .sh)
    out="$out $id"
  done
  printf '%s\n' "${out# }"
}

# Purpose: load a profile — source the file + check the required fields
#   and that GENCTL_PROFILE_ID matches the file name. The fields land in
#   GENCTL_* globals (the prefix = isolation; the source is the profile file).
#
# Side effects: sets GENCTL_PROFILE_ID/DESC/MEDIUM/MODEL_GB/RAM_GATE_GIB/
#   MODEL_DIR/CHECK_FILE/DOWNLOAD_ARGS/SERVE_ARGS.
#
# @param 1: string     # profile id (the profiles/<id>.sh file)
# @returns never      # an unknown/broken profile → die (rc 1)
profile_load() {
  local id="$1" f="$PROFILES_DIR/$1.sh" var
  [ -f "$f" ] || die "unknown profile '$1'. Available: $(profile_list)"
  # shellcheck disable=SC1090
  source "$f"
  [ "$GENCTL_PROFILE_ID" = "$id" ] || die "profile '$1': GENCTL_PROFILE_ID=$GENCTL_PROFILE_ID does not match the file name"
  for var in GENCTL_PROFILE_DESC GENCTL_MODEL_GB GENCTL_RAM_GATE_GIB \
    GENCTL_MODEL_DIR GENCTL_CHECK_FILE GENCTL_SERVE_ARGS; do
    [ -n "${!var:-}" ] || die "profile '$1': missing required field $var"
  done
  [ -n "${GENCTL_DOWNLOAD_ARGS:-}${GENCTL_DOWNLOAD_CMD:-}" ] ||
    die "profile '$1': neither GENCTL_DOWNLOAD_ARGS nor GENCTL_DOWNLOAD_CMD is set"
  isint "$GENCTL_MODEL_GB" || die "profile '$1': GENCTL_MODEL_GB is not an integer ('$GENCTL_MODEL_GB')"
  isint "$GENCTL_RAM_GATE_GIB" || die "profile '$1': GENCTL_RAM_GATE_GIB is not an integer ('$GENCTL_RAM_GATE_GIB')"
  GENCTL_MEDIUM="${GENCTL_MEDIUM:-image}" # medium: image (gen/edit) | mesh | video
  case "$GENCTL_MEDIUM" in
  image | mesh | video) ;;
  *) die "profile '$1': GENCTL_MEDIUM='$GENCTL_MEDIUM' — expected image, mesh or video" ;;
  esac
}

# Purpose: the start RAM gate (SPEC §1/§11) — free RAM (the Halo unified
#   pool) must cover the profile threshold; on refusal — a "free up memory"
#   recipe WITHOUT naming what to stop (products are independent; the user
#   decides).
#
# @param 1: integer   # the threshold in whole GiB (GENCTL_RAM_GATE_GIB)
# @returns never     # not enough → die rc 1
ram_gate_check() {
  local gate="$1" free
  free=$(ram_available_gib)
  [ "$free" -ge "$gate" ] || die "RAM gate: ${free} GiB free, profile needs >= ${gate} GiB. Free up RAM — stop other heavy workloads on this machine — and retry. (Strix Halo unified pool: MemAvailable covers both model and decode.)"
}
