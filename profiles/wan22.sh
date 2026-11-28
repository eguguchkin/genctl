# ── профиль: Wan 2.2 TI2V-5B FastWan turbo int8 (video) ─────────────────────
# Лёгкая видео-модель движка: T2V и I2V одним DiT, дефолты 1280×704 · 33 кадра
# · 24 fps, turbo = 4 шага CFG 1.0 UniPC (дистилляция запечена). Звука нет.
# Медиум video: gen/edit отказывают с рецептом, работает genctl video.
# Файлы: thenoise docs/models/wan22.md; int8-репаки — thenoise-ai/diffusion-
# models (не gated).
GENCTL_PROFILE_ID=wan22
GENCTL_PROFILE_DESC="Wan 2.2 TI2V-5B FastWan turbo int8 — видео T2V/I2V (video)"
GENCTL_MEDIUM=video
GENCTL_MODEL_GB=13 # ~12.3 GiB: DiT 4.7 + UMT5 int8 6.3 + VAE 1.3
GENCTL_RAM_GATE_GIB=18
GENCTL_MODEL_DIR=wan22
GENCTL_CHECK_FILE=wan22/split_files/diffusion_models/fastwan2.2_ti2v-5b_int8_convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model wan22 --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/wan22/split_files/diffusion_models/fastwan2.2_ti2v-5b_int8_convrot.safetensors --text-encoder @MODELS@/wan22/split_files/text_encoders/umt5_xxl_int8_convrot.safetensors --vae @MODELS@/wan22/split_files/vae/wan2.2_vae.safetensors"
# смоук: минимум лестницы кодека (4n+1), released-шаги turbo, чуть меньше натива
GENCTL_SMOKE_FRAMES=5
GENCTL_SMOKE_STEPS=4
GENCTL_SMOKE_SIZE=704x480
GENCTL_SMOKE_TIMEOUT=900 # первый клип = компиляция, минут 10 потолок
