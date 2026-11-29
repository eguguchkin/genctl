# ── профиль: Flux.2 Klein 4B int8 (image) ────────────────────────────────────
# Самый быстрый эдитор движка: 4 шага, guidance 1.0, и в отличие от turbo-
# моделей настоящий edit (референс-картинки + инструкция), reference-latent
# KV-cache (для него нужен KV-чекпойнт — наш int8 без него: эдит работает,
# просто без ускорителя кэша). Дефолт 1024×1024 · 4 шага · CFG 1.0 — рецепт
# совпадает с чекпойнтом, движковый дефолт правдивый. Медиум image:
# gen и edit работают как у всех image-профилей.
# Файлы: thenoise docs/models/flux2-klein.md; int8-DiT — wraps/FLUX.2-klein-
# 4B-INT8-ConvRot-ComfyUI, VAE/TE — Comfy-Org (не gated). DiT ложится плоско,
# VAE/TE — в split_files/ (репо-лейаут recreates download.py).
GENCTL_PROFILE_ID=klein4b-int8
GENCTL_PROFILE_DESC="Flux.2 Klein 4B int8 — 4 steps, gen+edit (image)"
GENCTL_MODEL_GB=12 # ~11.6 GiB: DiT int8 3.8 + Qwen3-4B 7.5 + VAE 0.3
GENCTL_RAM_GATE_GIB=16
GENCTL_MODEL_DIR=klein4b
GENCTL_CHECK_FILE=klein4b/flux-2-klein-4b-int8-convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model klein --variant 4b --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/klein4b/flux-2-klein-4b-int8-convrot.safetensors --vae @MODELS@/klein4b/split_files/vae/flux2-vae.safetensors --text-encoder @MODELS@/klein4b/split_files/text_encoders/qwen_3_4b.safetensors"
