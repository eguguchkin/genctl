# shellcheck shell=bash
# ── preflight: зависимости (И1) + GPU-подготовка + порт ──────────────────────

# Purpose: поднять недостающие зависимости голой Ubuntu (sudo точечно,
#   идемпотентно). python3 считаем присутствующим (Ubuntu base); podman —
#   ставим apt'ом при отсутствии.
#
# @returns never   # python3 нет → die (не чиним: не бывает на Ubuntu)
preflight_deps() {
  command -v python3 >/dev/null || die "python3 не найден — genctl нужен для watch/status (на Ubuntu есть из коробки)"
  if ! command -v podman >/dev/null; then
    log "podman не найден — ставлю (sudo apt-get, точечно)"
    if ! { sudo apt-get update -qq && sudo apt-get install -y podman; }; then
      die "установка podman не удалась — поставь вручную: sudo apt-get install podman"
    fi
  fi
}

# Purpose: GPU-подготовка (ROCm-машина обязательна): узлы /dev/kfd + /dev/dri,
#   юзер в группе-владельце /dev/kfd; если нет — usermod + честный
#   «требуется перелогин» (llmctl-паттерн).
#
# @returns never
preflight_gpu() {
  [ -e /dev/kfd ] && [ -e /dev/dri ] || die "нет /dev/kfd и/или /dev/dri — genctl таргетит AMD ROCm машину (Strix Halo)"
  if [ ! -w /dev/kfd ]; then
    local gid
    gid=$(kfd_gid)
    warn "нет доступа на запись к /dev/kfd — добавляю юзера в группу $gid"
    sudo usermod -aG "$gid" "$(id -un)" ||
      die "usermod не удался — добавь юзера в группу $gid вручную"
    die "требуется перелогин: группа применяется к сессии при входе. Перелогинься и повтори."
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
    die "порт $2 уже отвечает — если это стек genctl: genctl stop; иначе освободи порт (genctl start --port N)"
  fi
}
