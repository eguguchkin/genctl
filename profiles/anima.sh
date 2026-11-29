# ── profile: Anima Turbo ─────────────────────────────────────────────────────
# Fields — SPEC §4; checkpoint paths — thenoise docs/models/anima.md + its
# docker-compose (anima service). The GENCTL_* prefix sources into the
# current shell without collisions.
GENCTL_PROFILE_ID=anima
GENCTL_PROFILE_DESC="Anima Turbo — tiny and fast (gen)"
GENCTL_MODEL_GB=6      # download size (pull forecast)
GENCTL_RAM_GATE_GIB=10 # start RAM gate (SPEC §11: conservative)
GENCTL_MODEL_DIR=anima # subdirectory in /models
GENCTL_CHECK_FILE=anima/split_files/diffusion_models/anima-turbo-v1.0.safetensors
GENCTL_DOWNLOAD_ARGS="--model anima"
GENCTL_SERVE_ARGS="--dit @MODELS@/anima/split_files/diffusion_models/anima-turbo-v1.0.safetensors --vae @MODELS@/anima/split_files/vae/qwen_image_vae.safetensors --text-encoder @MODELS@/anima/split_files/text_encoders/qwen_3_06b_base.safetensors"
