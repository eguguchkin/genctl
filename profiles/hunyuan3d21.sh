# ── profile: Hunyuan3D 2.1 shape (mesh) ──────────────────────────────────────
# The engine's only 3D model: image → printable mesh (.glb/.obj/.stl),
# geometry only. One checkpoint (--dit): transformer + image conditioner +
# shape codec; no text encoder — the condition is the image. Medium mesh:
# gen/edit refuse on this profile with a recipe; instead of gen — genctl
# mesh <image>. Model defaults: 30 steps, guidance 5.0, 384³ crop
# (thenoise docs/models/hunyuan3d-2.1.md). The file sits at the HF repo root
# — fetched flat into hunyuan3d-2.1/.
GENCTL_PROFILE_ID=hunyuan3d21
GENCTL_PROFILE_DESC="Hunyuan3D 2.1 shape — image to 3D mesh (mesh)"
GENCTL_MEDIUM=mesh     # mesh medium: gen/edit refuse, genctl mesh works
GENCTL_MODEL_GB=7      # ~6.9 GB download
GENCTL_RAM_GATE_GIB=12 # fp16 checkpoint + the 384³ crop
GENCTL_MODEL_DIR=hunyuan3d-2.1
GENCTL_CHECK_FILE=hunyuan3d-2.1/hunyuan_3d_v2.1.safetensors
GENCTL_DOWNLOAD_ARGS="--model hunyuan3d21"
GENCTL_SERVE_ARGS="--dit @MODELS@/hunyuan3d-2.1/hunyuan_3d_v2.1.safetensors"
