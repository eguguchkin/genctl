# ── профиль: Flux.3 Image Klein INT8-ConvRot (BFL) ───────────────────────────
# Лучшее качество на гигабайт (T2I 1040 / Edit 1068), 15 шагов, edit одним
# DiT. scripts/download.py НЕ имеет flux3-entry (gated-репо) — качаем тремя
# файлами прямым hf_hub_download (core/tpl/hf-fetch.py), репо-пути → плоско.
# Требует: принятая лицензия на странице модели; HF-токен запрашивается при
#   pull/start (GENCTL_HF_GATED=1 ниже) и хранится в .data/hf-token (600).
# shortcut: имена файлов из живого HF-tree, доки flux3.md им не соответствуют
#   (там старые имена без путей), — сверять при апгрейде образа.
GENCTL_PROFILE_ID=flux3-int8
GENCTL_PROFILE_DESC="Flux.3 Image Klein INT8-ConvRot (gen+edit, gated HF)"
GENCTL_MODEL_GB=11
GENCTL_RAM_GATE_GIB=15
GENCTL_MODEL_DIR=klein3
GENCTL_CHECK_FILE=klein3/flux3-image-klein-int8-convrot.safetensors
GENCTL_HF_GATED=1 # gated-репо: без токена start/pull спросят его (или дадут рецепт)
GENCTL_DOWNLOAD_ARGS=""
GENCTL_DOWNLOAD_CMD="--rm --entrypoint /opt/thenoise/bin/python3 -v @MODELS@:/models @ENVFILE@ @SCRIPT@ $GENCTL_IMAGE /opt/hf-fetch.py black-forest-labs/flux-3-image-klein-comfy /models/klein3 diffusion_models/flux3-image-klein-int8-convrot.safetensors vae/flux2-vae.safetensors text_encoders/qwen3vl_4b_int8_convrot.safetensors"
GENCTL_SERVE_ARGS="--dit @MODELS@/klein3/flux3-image-klein-int8-convrot.safetensors --vae @MODELS@/klein3/flux2-vae.safetensors --text-encoder @MODELS@/klein3/qwen3vl_4b_int8_convrot.safetensors"
