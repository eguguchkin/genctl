# ── profile: Flux.3 Image Klein INT8-ConvRot (BFL) ───────────────────────────
# The best quality per gigabyte (T2I 1040 / Edit 1068), 15 steps, edit in one
# DiT. scripts/download.py has NO flux3 entry (gated repo) — we fetch three
# files via a direct hf_hub_download (core/opt/hf-fetch.py), repo paths → flat.
# Requires: the license accepted on the model page; the HF token is asked for
#   at pull/start (GENCTL_HF_GATED=1 below) and stored in .data/hf-token (600).
# shortcut: file names taken from the live HF tree, the flux3.md docs do not
#   match them (they list old names without paths) — recheck on an image upgrade.
GENCTL_PROFILE_ID=flux3-int8
GENCTL_PROFILE_DESC="Flux.3 Image Klein INT8-ConvRot (gen+edit, gated HF)"
GENCTL_MODEL_GB=11
GENCTL_RAM_GATE_GIB=15
GENCTL_MODEL_DIR=klein3
GENCTL_CHECK_FILE=klein3/flux3-image-klein-int8-convrot.safetensors
GENCTL_HF_GATED=1 # gated repo: without a token start/pull ask for it (or give a recipe)
GENCTL_DOWNLOAD_ARGS=""
GENCTL_DOWNLOAD_CMD="--rm --entrypoint /opt/thenoise/bin/python3 -v @MODELS@:/models @ENVFILE@ @SCRIPT@ $GENCTL_IMAGE /opt/hf-fetch.py black-forest-labs/flux-3-image-klein-comfy /models/klein3 diffusion_models/flux3-image-klein-int8-convrot.safetensors vae/flux2-vae.safetensors text_encoders/qwen3vl_4b_int8_convrot.safetensors"
GENCTL_SERVE_ARGS="--dit @MODELS@/klein3/flux3-image-klein-int8-convrot.safetensors --vae @MODELS@/klein3/flux2-vae.safetensors --text-encoder @MODELS@/klein3/qwen3vl_4b_int8_convrot.safetensors"
