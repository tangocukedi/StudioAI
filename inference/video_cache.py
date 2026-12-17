"""Prepare only the Diffusers components for text and first-frame generation."""

import modal

from inference.modal_runtime import runtime_image
from inference.video_model import BUNDLE, MODEL_ID, MOUNT, REVISION, VOLUME_NAME

app = modal.App("studio-minimax-h3-cache")
volume = modal.Volume.from_name(VOLUME_NAME, create_if_missing=True)
COMPONENTS = (
    "transformer",
    "text_encoder",
    "vae",
    "audio_vae",
    "scheduler",
    "audio_scheduler",
    "tokenizer",
    "processor",
)


@app.function(
    image=runtime_image("download", H3_MODEL_REVISION=REVISION),
    volumes={MOUNT: volume},
    timeout=14400,
    max_containers=1,
    retries=0,
)
def download() -> None:
    from huggingface_hub import snapshot_download

    marker = BUNDLE / "READY"
    if marker.is_file():
        return
    snapshot_download(
        MODEL_ID,
        revision=REVISION,
        local_dir=BUNDLE,
        allow_patterns=[
            "modular_model_index.json",
            "model_index.json",
            "LICENSE",
            *(f"{part}/*" for part in COMPONENTS),
        ],
    )
    volume.commit()
    marker.touch()
    volume.commit()


@app.function(
    image=runtime_image("download", H3_MODEL_REVISION=REVISION),
    volumes={MOUNT: volume},
    timeout=14400,
    max_containers=1,
    retries=0,
)
def download_swap() -> None:
    import hashlib
    import json

    from huggingface_hub import snapshot_download

    from inference.video_model import SWAP_DIR, SWAP_FILE, SWAP_REPO, SWAP_REVISION, SWAP_SHA256

    if not (BUNDLE / "READY").exists():
        raise RuntimeError("Prepare the shared H3 components first.")
    snapshot_download(
        MODEL_ID, revision=REVISION, local_dir=BUNDLE, allow_patterns=["transformer_ref/*"]
    )
    snapshot_download(
        SWAP_REPO,
        revision=SWAP_REVISION,
        local_dir=SWAP_DIR,
        allow_patterns=[SWAP_FILE, "LICENSE", "NOTICE"],
    )
    with (SWAP_DIR / SWAP_FILE).open("rb") as adapter:
        if hashlib.file_digest(adapter, "sha256").hexdigest() != SWAP_SHA256:
            raise RuntimeError("Unexpected adapter checksum.")
    ref = BUNDLE / "transformer_ref"
    index = json.loads((ref / "diffusion_pytorch_model.safetensors.index.json").read_text())
    shards = set(index["weight_map"].values())
    if not shards or not all((ref / name).is_file() for name in shards):
        raise RuntimeError("Missing reference transformer shards.")
    volume.commit()
    (SWAP_DIR / "READY").touch()
    volume.commit()
    print(f"Verified {len(shards)} reference shards and Character Swap V1.5 checksum.")


@app.function(
    image=runtime_image("download", H3_MODEL_REVISION=REVISION),
    volumes={MOUNT: volume},
    timeout=1800,
    max_containers=1,
    retries=0,
)
def download_turbo() -> None:
    import hashlib

    from huggingface_hub import hf_hub_download

    from inference.video_model import (
        TURBO_DIR,
        TURBO_REPO,
        TURBO_REVISION,
        TURBO_WEIGHTS,
        turbo_file,
    )

    for mode, digest in TURBO_WEIGHTS.items():
        path = hf_hub_download(
            TURBO_REPO, turbo_file(mode), revision=TURBO_REVISION, local_dir=TURBO_DIR
        )
        with open(path, "rb") as weights:
            if hashlib.file_digest(weights, "sha256").hexdigest() != digest:
                raise RuntimeError(f"Unexpected {mode} Turbo checksum.")
    volume.commit()
    (TURBO_DIR / "READY").touch()
    volume.commit()
