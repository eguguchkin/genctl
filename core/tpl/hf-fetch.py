import os
import shutil
import sys

# Purpose: скачивание N файлов из одного HF-репо плоско в каталог (без
#   layout-подкаталогов репо) — для моделей вне scripts/download.py (flux3).
#   Токен читает huggingface_hub стандартно (HF_TOKEN env или
#   ~/.cache/huggingface/token — маунтится genctl'ом).
#
# @param 1: string    # repo id ("black-forest-lab/…")
# @param 2: string    # каталог назначения
# @param 3..N: string # имена файлов в репо (плоско)
repo, outdir, *files = sys.argv[1:]
from huggingface_hub import hf_hub_download  # noqa: E402

os.makedirs(outdir, exist_ok=True)

for name in files:
    src = hf_hub_download(repo, name)
    # репо хранит по подкаталогам (diffusion_models/…) — кладём плоско
    dst = f"{outdir}/{name.rsplit('/', 1)[-1]}"
    shutil.copy(src, dst)
    print("ok:", dst)
