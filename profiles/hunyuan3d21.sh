# ── профиль: Hunyuan3D 2.1 shape (mesh) ──────────────────────────────────────
# Единственная 3D-модель движка: картинка → печатный меш (.glb/.obj/.stl),
# только геометрия. Один чекпойнт (--dit): transformer + image-conditioner +
# shape-codec; текстового энкодера нет — условие картинка. Медиум mesh:
# gen/edit на этом профиле отказывают с рецептом, вместо gen — genctl mesh
# <картинка>. Дефолты модели: 30 шагов, guidance 5.0, срез 384³
# (thenoise docs/models/hunyuan3d-2.1.md). Файл в репо HF лежит в корне —
# качается плоско в hunyuan3d-2.1/.
GENCTL_PROFILE_ID=hunyuan3d21
GENCTL_PROFILE_DESC="Hunyuan3D 2.1 shape — картинка → 3D-меш (mesh)"
GENCTL_MEDIUM=mesh                       # mesh-медиум: gen/edit отказывают, работает genctl mesh
GENCTL_MODEL_GB=7                        # ~6.9 GB скачка
GENCTL_RAM_GATE_GIB=12                   # fp16-чекпойнт + срез 384³
GENCTL_MODEL_DIR=hunyuan3d-2.1
GENCTL_CHECK_FILE=hunyuan3d-2.1/hunyuan_3d_v2.1.safetensors
GENCTL_DOWNLOAD_ARGS="--model hunyuan3d21"
GENCTL_SERVE_ARGS="--dit @MODELS@/hunyuan3d-2.1/hunyuan_3d_v2.1.safetensors"
