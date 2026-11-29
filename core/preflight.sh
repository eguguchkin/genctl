# shellcheck shell=bash
# ── preflight: зависимости (И1) + GPU-подготовка + порт ──────────────────────

# Purpose: поднять недостающие зависимости голой Ubuntu (sudo точечно,
#   идемпотентно). python3 считаем присутствующим (Ubuntu base); podman —
#   ставим apt'ом при отсутствии.
#
# @returns never   # python3 нет → die (не чиним: не бывает на Ubuntu)
preflight_deps() {
  command -v python3 >/dev/null || die "python3 not found — genctl needs it for watch/status (preinstalled on Ubuntu)"
  if ! command -v podman >/dev/null; then
    log "podman not found — installing (sudo apt-get, targeted)"
    if ! { sudo apt-get update -qq && sudo apt-get install -y podman; }; then
      die "podman install failed — install manually: sudo apt-get install podman"
    fi
  fi
}

# Purpose: GPU-подготовка (ROCm-машина обязательна): узлы /dev/kfd + /dev/dri,
#   юзер в группе-владельце /dev/kfd; если нет — usermod + честный
#   «требуется перелогин».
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

# Purpose: порт свободен? Если на bind:port уже кто-то отвечает — отказ с
#   рецептом (возможно наш же живой стек — тогда genctl stop).
#
# @param 1: string   # bind (диагностика)
# @param 2: string   # порт
# @returns never
preflight_port() {
  if curl -fsS --max-time 2 "http://127.0.0.1:$2/" >/dev/null 2>&1; then
    die "port $2 already answers — if it is a genctl stack: genctl stop; otherwise free the port (genctl start --port N)"
  fi
}
