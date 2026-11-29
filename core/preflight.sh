# shellcheck shell=bash
# ── preflight: dependencies (I1) + GPU preparation + the port ───────────────

# Purpose: raise the missing dependencies of a bare Ubuntu (targeted sudo,
#   idempotent). python3 is assumed present (Ubuntu base); podman is
#   installed via apt when missing.
#
# @returns never   # no python3 → die (not fixed: it does not happen on Ubuntu)
preflight_deps() {
  command -v python3 >/dev/null || die "python3 not found — genctl needs it for watch/status (preinstalled on Ubuntu)"
  if ! command -v podman >/dev/null; then
    log "podman not found — installing (sudo apt-get, targeted)"
    if ! { sudo apt-get update -qq && sudo apt-get install -y podman; }; then
      die "podman install failed — install manually: sudo apt-get install podman"
    fi
  fi
}

# Purpose: GPU preparation (a ROCm machine is mandatory): /dev/kfd + /dev/dri
#   nodes, the user in the group owning /dev/kfd; if not — usermod + an
#   honest "re-login required".
#
# @returns never
preflight_gpu() {
  [ -e /dev/kfd ] && [ -e /dev/dri ] || die "no /dev/kfd and/or /dev/dri — genctl targets an AMD ROCm machine (Strix Halo)"
  if [ ! -w /dev/kfd ]; then
    local gid
    gid=$(kfd_gid)
    warn "no write access to /dev/kfd — adding user to group $gid"
    sudo usermod -aG "$gid" "$(id -un)" ||
      die "usermod failed — add the user to group $gid manually"
    die "re-login required: group membership applies at login. Log out and back in, then retry."
  fi
}

# Purpose: is the port free? If something already answers on bind:port —
#   refuse with a recipe (possibly our own live stack — then genctl stop).
#
# @param 1: string   # bind (for diagnostics)
# @param 2: string   # the port
# @returns never
preflight_port() {
  if curl -fsS --max-time 2 "http://127.0.0.1:$2/" >/dev/null 2>&1; then
    die "port $2 already answers — if it is a genctl stack: genctl stop; otherwise free the port (genctl start --port N)"
  fi
}
