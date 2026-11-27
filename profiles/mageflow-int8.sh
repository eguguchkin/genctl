# ── профиль: Mage-Flow Turbo INT8-ConvRot (Microsoft) ────────────────────────
# Самый быстрый: 4 шага (доки: «две секунды»), gen+edit (edit-DiT отдельно —
# скачивается тем же pull). INT8 только DiT; TE/VAE bf16 — download.py
# (_mage_flow_jobs). ВНИМАНИЕ: если понадобится edit — скажи, добавлю второй
# DiT в serve-аргументы (edit_stem int8 из того же сета).
GENCTL_PROFILE_ID=mageflow-int8
GENCTL_PROFILE_DESC="Mage-Flow Turbo INT8-ConvRot (gen, максимальная скорость)"
GENCTL_MODEL_GB=18
GENCTL_RAM_GATE_GIB=23
GENCTL_MODEL_DIR=mage_flow
GENCTL_CHECK_FILE=mage_flow/diffusion_models/mage_flow_turbo_int8_convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model mage-flow --int8-convrot"
GENCTL_SERVE_ARGS="--dit @MODELS@/mage_flow/diffusion_models/mage_flow_turbo_int8_convrot.safetensors --vae @MODELS@/mage_flow/vae/mage_flow_vae_bf16.safetensors --text-encoder @MODELS@/mage_flow/text_encoders/qwen3vl_4b_bf16.safetensors"
