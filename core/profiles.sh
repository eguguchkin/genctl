# shellcheck shell=bash
# ── реестр профилей: файл profiles/<id>.sh с переменными GENCTL_* (SPEC §4) ──

# Purpose: список доступных профилей — подкаталог profiles/ (один файл = один
#   профиль; новое поле = новая переменная, без позиционных сдвигов).
#
# @stdout string     # id через пробел (лексикографически)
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

# Purpose: загрузить профиль — source файла + проверка обязательных полей
#   и совпадения GENCTL_PROFILE_ID с именем файла. Поля попадают в глобалы
#   GENCTL_* (префикс = изоляция; исходник — файл профиля).
#
# Side effects: sets GENCTL_PROFILE_ID/DESC/MEDIUM/MODEL_GB/RAM_GATE_GIB/
#   MODEL_DIR/CHECK_FILE/DOWNLOAD_ARGS/SERVE_ARGS.
#
# @param 1: string     # id профиля (файл profiles/<id>.sh)
# @returns never      # неизвестный/битый профиль → die (rc 1)
profile_load() {
  local id="$1" f="$PROFILES_DIR/$1.sh" var
  [ -f "$f" ] || die "неизвестный профиль '$1'. Доступны: $(profile_list)"
  # shellcheck disable=SC1090
  source "$f"
  [ "$GENCTL_PROFILE_ID" = "$id" ] || die "профиль '$1': GENCTL_PROFILE_ID=$GENCTL_PROFILE_ID не совпадает с именем файла"
  for var in GENCTL_PROFILE_DESC GENCTL_MODEL_GB GENCTL_RAM_GATE_GIB \
    GENCTL_MODEL_DIR GENCTL_CHECK_FILE GENCTL_SERVE_ARGS; do
    [ -n "${!var:-}" ] || die "профиль '$1': не задано обязательное поле $var"
  done
  [ -n "${GENCTL_DOWNLOAD_ARGS:-}${GENCTL_DOWNLOAD_CMD:-}" ] ||
    die "профиль '$1': не задано ни GENCTL_DOWNLOAD_ARGS, ни GENCTL_DOWNLOAD_CMD"
  isint "$GENCTL_MODEL_GB" || die "профиль '$1': GENCTL_MODEL_GB не целое ('$GENCTL_MODEL_GB')"
  isint "$GENCTL_RAM_GATE_GIB" || die "профиль '$1': GENCTL_RAM_GATE_GIB не целое ('$GENCTL_RAM_GATE_GIB')"
  GENCTL_MEDIUM="${GENCTL_MEDIUM:-image}" # медиум: image (gen/edit) | mesh | video
  case "$GENCTL_MEDIUM" in
  image | mesh | video) ;;
  *) die "профиль '$1': GENCTL_MEDIUM='$GENCTL_MEDIUM' — жду image, mesh или video" ;;
  esac
}

# Purpose: RAM-гейт старта (SPEC §1/§11) — свободная RAM (единый пул Halo)
#   должна покрывать порог профиля; при отказе — рецепт «освободи память»
#   БЕЗ указания чем именно (продукты независимы; решение пользователя).
#
# @param 1: integer   # порог в целых GiB (GENCTL_RAM_GATE_GIB)
# @returns never     # не хватает → die rc 1
ram_gate_check() {
  local gate="$1" free
  free=$(ram_available_gib)
  [ "$free" -ge "$gate" ] || die "RAM-гейт: свободно ${free} GiB, профиль требует ≥ ${gate} GiB. Освободи оперативную память — останови другие нагруженные стеки на машине — и повтори. (Единый пул Halo: MemAvailable = память и под модель, и под декод.)"
}
