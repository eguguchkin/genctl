# ── профиль: Anima Turbo ─────────────────────────────────────────────────────
# Поля — SPEC §4; пути чекпойнтов — thenoise docs/models/anima.md + их
# docker-compose (anima service). GENCTL_* префикс — исходник в текущий
# шелл без коллизий.
GENCTL_PROFILE_ID=anima
GENCTL_PROFILE_DESC="Anima Turbo — маленькая и быстрая (gen)"
GENCTL_MODEL_GB=6                        # размер скачки (прогноз pull)
GENCTL_RAM_GATE_GIB=10                   # RAM-гейт старта (SPEC §11: консервативен)
GENCTL_MODEL_DIR=anima                   # подкаталог в /models
GENCTL_CHECK_FILE=anima/split_files/diffusion_models/anima-turbo-v1.0.safetensors
GENCTL_DOWNLOAD_ARGS="--model anima"
GENCTL_SERVE_ARGS="--dit @MODELS@/anima/split_files/diffusion_models/anima-turbo-v1.0.safetensors --vae @MODELS@/anima/split_files/vae/qwen_image_vae.safetensors --text-encoder @MODELS@/anima/split_files/text_encoders/qwen_3_06b_base.safetensors"
