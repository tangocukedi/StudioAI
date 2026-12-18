"""Private MiniMax-H3 video generation with a cached BF16 pipeline."""

import os
import resource
from datetime import UTC, datetime
from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory
from time import monotonic
from typing import TYPE_CHECKING
from uuid import UUID

import modal
from PIL import Image

from inference.modal_runtime import runtime_image
from inference.r2 import R2Storage
from inference.video_model import (
    APP_NAME,
    BUNDLE,
    CANVASES,
    DEFAULT_FRAMES,
    FPS,
    FRAME_OPTIONS,
    MODEL_ID,
    MOUNT,
    REVISION,
    SWAP_DIR,
    SWAP_FILE,
    TURBO_DIR,
    VOLUME_NAME,
    turbo_file,
)

if TYPE_CHECKING:
    from diffusers import ModularPipeline


def configure_canvas(pipe: "ModularPipeline", resolution: str, *, turbo_swap: bool) -> None:
    if resolution == "auto":
        resolution = "540p" if turbo_swap else "native"
    if resolution not in CANVASES:
        raise ValueError("Unsupported video resolution.")
    # Reset on every request, including auto, because containers serve multiple jobs.
    edge, area = CANVASES[resolution]
    pipe.update_components(canvas_short_edge=edge, canvas_max_pixels=area)


def video_canvas(pipe: "ModularPipeline", width: int, height: int) -> tuple[int, int]:
    from diffusers.modular_pipelines.minimax_h3.modular_pipeline import resolve_canvas_size

    canvas: tuple[int, int] = resolve_canvas_size(
        width,
        height,
        pipe.canvas_multiple,
        pipe.config.canvas_short_edge,
        pipe.config.canvas_max_pixels,
    )
    return canvas


app = modal.App(APP_NAME)
volume = modal.Volume.from_name(VOLUME_NAME)


@app.cls(
    image=runtime_image("video", HF_HUB_OFFLINE="1", H3_MODEL_REVISION=REVISION),
    gpu=os.getenv("H3_GPU_TYPE", "H200"),
    memory=196608,
    volumes={MOUNT: volume.with_mount_options(read_only=True)},
    min_containers=0,
    max_containers=1,
    scaledown_window=30,
    startup_timeout=1200,
    timeout=5400,
    retries=0,
)
class VideoInference:
    turbo: bool = modal.parameter(default=False)
    character_swap: bool = modal.parameter(default=False)

    @modal.enter()
    def load(self) -> None:
        import torch
        from diffusers import ComponentsManager, ModularPipeline

        started = monotonic()
        if not (BUNDLE / "READY").is_file():
            raise RuntimeError("Prepare the MiniMax-H3 model cache before inference.")
        manager = ComponentsManager()
        if self.character_swap:
            if not (SWAP_DIR / "READY").is_file():
                raise RuntimeError("Prepare Character Swap V1.5 first.")
            self.pipe = ModularPipeline.from_pretrained(
                str(BUNDLE), workflow="ref2va", components_manager=manager
            )
            self.pipe.load_components(dtype=torch.bfloat16)
            self.pipe.processor.video_processor.cap_pixels_per_frame = True
            self.pipe.load_lora_weights(
                str(SWAP_DIR),
                weight_name=SWAP_FILE,
                adapter_name="swap",
                load_into_transformer_ref=True,
                local_files_only=True,
            )
            if "swap" not in self.pipe.transformer_ref.peft_config:
                raise RuntimeError("Character Swap adapter did not load.")
        else:
            self.pipe = ModularPipeline.from_pretrained(str(BUNDLE), components_manager=manager)
            self.pipe.load_components(workflow="fl2va", dtype=torch.bfloat16)
        if self.turbo:
            if not (TURBO_DIR / "READY").is_file():
                raise RuntimeError("Prepare the Turbo adapters first.")
            self.pipe.load_lora_weights(
                str(TURBO_DIR),
                weight_name=turbo_file("ref2v" if self.character_swap else "fl2v"),
                adapter_name="turbo",
                load_into_transformer_ref=self.character_swap,
                local_files_only=True,
            )
            self.pipe.scheduler.set_shift(6.0)
            self.pipe.audio_scheduler.set_shift(3.0)
        manager.enable_auto_cpu_offload(device="cuda", memory_reserve_margin="12GB")
        self.load_seconds = monotonic() - started
        print(f"h3_load seconds={self.load_seconds:.1f}", flush=True)

    @modal.method()
    def generate_to_r2(
        self,
        job_id: UUID,
        prompt: str,
        seed: int,
        frame: bytes | None,
        num_frames: int = DEFAULT_FRAMES,
        source: bytes | None = None,
        strength: float = 1.0,
        quality: str = "standard",
        resolution: str = "auto",
    ) -> dict[str, str]:
        import torch
        from diffusers.utils.export_utils import encode_video

        if not prompt.strip() or len(prompt) > 4000 or not 0 <= seed < 2**63:
            raise ValueError("Invalid video generation parameters.")
        if quality not in ("standard", "draft", "turbo") or self.turbo != (quality == "turbo"):
            raise ValueError("Invalid quality for this worker.")
        steps = {"standard": 49, "draft": 20, "turbo": 8}[quality]
        if num_frames not in FRAME_OPTIONS:
            raise ValueError("Unsupported video duration.")
        configure_canvas(self.pipe, resolution, turbo_swap=self.character_swap and self.turbo)
        image = None
        if frame is not None:
            with Image.open(BytesIO(frame), formats=["JPEG"]) as still:
                image = still.convert("RGB")
        inputs: dict[str, object] = {"image": image}
        aspect = image.size if image else (16, 9)
        if self.character_swap:
            from diffusers.modular_pipelines.minimax_h3 import (
                MiniMaxH3ImageReference,
                MiniMaxH3VideoReference,
            )

            if not source or image is None or not 0.1 <= strength <= 1.0:
                raise ValueError("Character Swap requires video, image and valid strength.")
            with TemporaryDirectory() as directory:
                clip = Path(directory) / "source.mp4"
                clip.write_bytes(source)
                video = MiniMaxH3VideoReference.from_file(str(clip))
            aspect = (video.frames.shape[2], video.frames.shape[1])
            inputs = {"references": [video, MiniMaxH3ImageReference(image=image)]}
            if self.turbo:
                self.pipe.transformer_ref.set_adapters(["swap", "turbo"], weights=[strength, 1.0])
            else:
                self.pipe.transformer_ref.set_adapters("swap", weights=strength)
            prompt = (
                "Replace the selected person in <Video 1> with the character in <Picture 1>. "
                "Keep the reference character's face, hair and clothing. "
                "Follow the source performance's pose, gaze, expression and movement. "
                "Preserve the scene and the other people. " + prompt
            )
        elif source is not None:
            raise ValueError("Video references require Character Swap.")
        height, width = video_canvas(self.pipe, *aspect)
        inputs.update(width=width, height=height)
        print(
            f"h3_video width={width} height={height} frames={num_frames} steps={steps}", flush=True
        )
        storage = R2Storage.from_env()
        torch.cuda.reset_peak_memory_stats()
        started = monotonic()
        with torch.inference_mode():
            result = self.pipe(
                prompt=prompt,
                **inputs,
                num_frames=num_frames,
                # MiniMaxH3Scheduler includes a terminal zero in the grid.
                num_inference_steps=steps + 1,
                generator=torch.Generator().manual_seed(seed),
                output=["videos", "audio", "sampling_rate"],
            )
        torch.cuda.synchronize()
        elapsed = monotonic() - started
        with TemporaryDirectory() as directory:
            output = Path(directory) / "clip.mp4"
            encode_video(
                result["videos"][0],
                fps=FPS,
                output_path=str(output),
                audio=result["audio"][0],
                audio_sample_rate=result["sampling_rate"],
            )
            metadata = {
                "job_id": str(job_id),
                "seed": str(seed),
                "model": MODEL_ID,
                "num_frames": str(num_frames),
                "quality": quality,
                "steps": str(steps),
                "width": str(width),
                "height": str(height),
                "load_seconds": str(self.load_seconds),
                # Linux ru_maxrss is the process high-water mark in KiB, including load.
                "process_peak_rss_bytes": str(
                    resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * 1024
                ),
                "peak_cuda_reserved_bytes": str(torch.cuda.max_memory_reserved()),
                "gpu": torch.cuda.get_device_name(0),
                "peak_cuda_bytes": str(torch.cuda.max_memory_allocated()),
                "model_revision": REVISION,
                "inference_seconds": str(elapsed),
                "completed_at": datetime.now(UTC).isoformat(),
            }
            if self.character_swap:
                metadata["adapter"] = SWAP_FILE
                metadata["strength"] = str(strength)
            key = storage.upload_video(job_id, output.read_bytes(), metadata)
        return {**metadata, "object_key": key}
