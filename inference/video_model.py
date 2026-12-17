"""MiniMax-H3 Diffusers checkpoint shared by the downloader, API and GPU worker."""

import os
import re
from pathlib import Path
from typing import Literal, get_args

APP_NAME = "studio-minimax-h3"
MODEL_ID = "MiniMaxAI/MiniMax-H3"
REVISION = os.getenv("H3_MODEL_REVISION", "101ecd0aa25532b6443c625340f095a617a2526a")
if not re.fullmatch(r"[a-f0-9]{40}", REVISION):
    raise ValueError("H3_MODEL_REVISION must be a full lowercase commit hash.")
VOLUME_NAME = "studio-minimax-h3-cache"
MOUNT = "/models"
BUNDLE = Path(MOUNT) / REVISION
VideoFrames = Literal[124, 192, 243, 294, 345]
FRAME_OPTIONS = get_args(VideoFrames)
DEFAULT_FRAMES: VideoFrames = 124
FPS = 24
VideoResolution = Literal["auto", "480p", "540p", "720p", "native"]
# Short-edge target and area limit before H3 snaps both axes to its latent grid.
CANVASES = {
    "480p": (480, 480 * 864),
    "540p": (544, 544 * 960),
    "720p": (720, 720 * 1280),
    "native": (768, 768 * 1344),
}

SWAP_REPO = "akatz-ai/MiniMax-H3-Character-Swap-LoRA"
SWAP_REVISION = "96ea3407b230b6f7df71c58c70e31df96bd7e533"
SWAP_FILE = "h3_character_swap_v1.5.safetensors"
SWAP_SHA256 = "8f2c3c3eba161df8d0c6099598b4730f641f5ce01e04cd16d2427cff8a35218f"
SWAP_DIR = BUNDLE / "adapters" / SWAP_REVISION

TURBO_REPO = "lightx2v/MiniMax-H3-Turbo"
TURBO_REVISION = "ff0edf44b7a96e1b1b4a0c84287dfe9f6a7d133e"
TURBO_DIR = BUNDLE / "adapters" / TURBO_REVISION
TURBO_WEIGHTS = {
    "fl2v": "9b0efe3613b43a84e30febaa43af27432ea9d0711eac7bba904b2556b175f6d4",
    "ref2v": "9bac880b1a5d7ac052171cf6cce769f0cceaaa42ffa51de4b8e41143a2bdd2d2",
}


def turbo_file(mode: str) -> str:
    return f"minimax_h3_{mode}_turbo_8step_v1.0_768p_bf16.safetensors"
