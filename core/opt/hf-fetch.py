import os
import shutil
import sys

# Purpose: download N files from one HF repo flat into a directory (without
#   the repo's layout subdirectories) — for models outside
#   scripts/download.py (flux3). The token is read by huggingface_hub in the
#   standard way (the HF_TOKEN env or ~/.cache/huggingface/token — mounted
#   by genctl).
#
# @param 1: string    # repo id ("black-forest-lab/…")
# @param 2: string    # the destination directory
# @param 3..N: string # file names in the repo (flat)
repo, outdir, *files = sys.argv[1:]
from huggingface_hub import hf_hub_download  # noqa: E402

os.makedirs(outdir, exist_ok=True)

for name in files:
    src = hf_hub_download(repo, name)
    # the repo keeps files in subdirectories (diffusion_models/…) — we store flat
    dst = f"{outdir}/{name.rsplit('/', 1)[-1]}"
    shutil.copy(src, dst)
    print("ok:", dst)
