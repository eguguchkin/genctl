# ── профиль: Flux.3 Image Klein INT8-ConvRot (BFL) ───────────────────────────
# Лучшее качество на гигабайт (T2I 1040 / Edit 1068 в ~6 GB), 15 шагов, edit.
# scripts/download.py НЕ имеет flux3-entry (gated-репо) — качаем тремя файлами
# прямым hf_hub_download (core/tpl/hf-fetch.py). Требует: HF-токен в
# .data/hf-token + принятую лицензию на странице модели у этого аккаунта.
# Файлы лежат ПЛОСКО (без diffusion_models/) — docs/models/flux3.md.
GENCTL_PROFILE_ID=flux3-int8
GENCTL_PROFILE_DESC="Flux.3 Image Klein INT8-ConvRot (gen+edit, gated HF)"
GENCTL_MODEL_GB=6
GENCTL_RAM_GATE_GIB=11
GENCTL_MODEL_DIR=klein3
GENCTL_CHECK_FILE=klein3/flux3_image_klein_sd_int8_convrot.safetensors
GENCTL_DOWNLOAD_ARGS=""
GENCTL_DOWNLOAD_CMD="--rm --entrypoint /opt/thenoise/bin/python3 -v @MODELS@:/models @ENVFILE@ @SCRIPT@ $GENCTL_IMAGE /opt/hf-fetch.py black-forest-labs/flux-3-image-klein-comfy /models/klein3 flux3_image_klein_sd_int8_convrot.safetensors flux2-vae.safetensors qwen3vl_4b_int8_convrot.safetensors"
GENCTL_SERVE_ARGS="--dit @MODELS@/klein3/flux3_image_klein_sd_int8_convrot.safetensors --vae @MODELS@/klein3/flux2-vae.safetensors --text-encoder @MODELS@/klein3/qwen3vl_4b_int8_convrot.safetensors"
