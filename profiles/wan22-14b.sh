# ── профиль: Wan 2.2 T2V-A14B 4-step int8 (video) ────────────────────────────
# Качественная видео-модель: два эксперта (high/low-noise), свап на сигма-
# границе — на 59.5 GiB машины оба лежат резидентно (doc предупреждает про
# 32 GiB-карты). Натив 832×480 · 33 кадра · 16 fps. Чекпойнт — 4-шаговая
# turbo-пара (публиковалась только int8-convrot): движковый дефолт —
# base-рецепт (40 шагов CFG 4.0), на турбо он закисает (факт EXP-V1:
# выгнанный job шёл 9/40) — GENCTL_VIDEO_* печёт turbo-рецепт в запрос.
# Медиум video: gen/edit отказывают, работает genctl video.
# Файлы: thenoise docs/models/wan22.md; int8-репаки — thenoise-ai/diffusion-
# models (не gated). Качается в тот же wan22/ (5B и 14B живут рядом, общая
# UMT5 int8 не перекачивается).
GENCTL_PROFILE_ID=wan22-14b
GENCTL_PROFILE_DESC="Wan 2.2 T2V-A14B 4-step int8 (два эксперта) — видео (video)"
GENCTL_MEDIUM=video
GENCTL_MODEL_GB=34 # ~33.5 GiB: 2×13.5 эксперта + UMT5 int8 6.3 + VAE 0.2
GENCTL_RAM_GATE_GIB=40
GENCTL_MODEL_DIR=wan22
GENCTL_CHECK_FILE=wan22/split_files/diffusion_models/wan2.2_t2v_high_noise_14B_4step_int8_convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model wan22-14b --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/wan22/split_files/diffusion_models/wan2.2_t2v_high_noise_14B_4step_int8_convrot.safetensors --dit-low @MODELS@/wan22/split_files/diffusion_models/wan2.2_t2v_low_noise_14B_4step_int8_convrot.safetensors --text-encoder @MODELS@/wan22/split_files/text_encoders/umt5_xxl_int8_convrot.safetensors --vae @MODELS@/wan22/split_files/vae/wan_2.1_vae.safetensors"
# turbo-рецепт дистиллята (движковый дефолт — base 40×4.0, на нём закисает)
GENCTL_VIDEO_STEPS=4
GENCTL_VIDEO_GUIDANCE=1.0
# смоук: минимум лестницы кодека (4n+1), turbo-рецепт
GENCTL_SMOKE_FRAMES=5
GENCTL_SMOKE_STEPS=4
GENCTL_SMOKE_GUIDANCE=1.0
GENCTL_SMOKE_SIZE=832x480
GENCTL_SMOKE_TIMEOUT=900 # первый клип = компиляция двух экспертов
