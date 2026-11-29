# ── profile: Mage-Flow Turbo edit int8 (image) ───────────────────────────────
# The edit half of the Mage-Flow pair. The engine takes ONE DiT per server and
# has no edit-slot flag, so editing runs on its own checkpoint/serve
# (docs/models/mage-flow.md: "use the matching _edit_ checkpoint for edit").
# Same shared TE/VAE and the same 4-step turbo recipe as the gen profile; gen
# also works here (any file of the pair loads under either command) — the gen
# quality canon lives in mageflow-int8. Weights share the mage_flow/ dir:
# the gen profile's default pull fetches BOTH DiTs, so after it this profile
# needs no download at all; --edit-only fills a machine that starts here.
GENCTL_PROFILE_ID=mageflow-edit-int8
GENCTL_PROFILE_DESC="Mage-Flow Turbo edit int8 — image editing (image)"
GENCTL_MODEL_GB=14 # edit-only: ~3.9 GiB DiT + 8.9 GB TE + VAE
GENCTL_RAM_GATE_GIB=23
GENCTL_MODEL_DIR=mage_flow
GENCTL_CHECK_FILE=mage_flow/diffusion_models/mage_flow_edit_turbo_int8_convrot.safetensors
GENCTL_DOWNLOAD_ARGS="--model mage-flow --int8-convrot --edit-only"
GENCTL_SERVE_ARGS="--dit @MODELS@/mage_flow/diffusion_models/mage_flow_edit_turbo_int8_convrot.safetensors --vae @MODELS@/mage_flow/vae/mage_flow_vae_bf16.safetensors --text-encoder @MODELS@/mage_flow/text_encoders/qwen3vl_4b_bf16.safetensors"
