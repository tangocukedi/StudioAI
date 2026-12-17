"""Bounds and normalizes inline still images before cloud submission."""

import base64
import binascii
from io import BytesIO

from PIL import Image, ImageOps, UnidentifiedImageError

IMAGE_LIMIT = 4 * 1024 * 1024
ENCODED_IMAGE_LIMIT = 4 * ((IMAGE_LIMIT + 2) // 3)


class InvalidImage(ValueError):
    pass


def normalize_image(encoded: str) -> bytes:
    try:
        source = base64.b64decode(encoded.encode("ascii"), validate=True)
        if len(source) > IMAGE_LIMIT:
            raise InvalidImage("Choose an image no larger than 4 MiB.")
        normalized = BytesIO()
        with Image.open(BytesIO(source), formats=["JPEG", "PNG", "WEBP"]) as image:
            if image.width * image.height > 16_000_000:
                raise InvalidImage("Choose an image with at most 16 megapixels.")
            if getattr(image, "is_animated", False):
                raise InvalidImage("Choose a still image.")
            with ImageOps.exif_transpose(image) as oriented:
                oriented.thumbnail((1280, 1280))
                oriented.convert("RGB").save(normalized, format="JPEG", quality=90)
    except (
        UnicodeEncodeError,
        binascii.Error,
        UnidentifiedImageError,
        OSError,
        Image.DecompressionBombError,
    ):
        raise InvalidImage("Choose a valid JPEG, PNG, or WebP image.") from None
    return normalized.getvalue()


def normalize_video(encoded: str) -> bytes:
    """Decode a bounded, local MP4/MOV before reserving a billable job."""
    import shutil
    import subprocess
    from pathlib import Path
    from tempfile import TemporaryDirectory

    ffmpeg = shutil.which("ffmpeg") or next(
        (
            path
            for path in ("/usr/local/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg")
            if Path(path).is_file()
        ),
        None,
    )
    if not ffmpeg:
        raise InvalidImage("Character Swap requires FFmpeg on this Mac.")
    try:
        source = base64.b64decode(encoded, validate=True)
        if len(source) > 24 * 1024 * 1024 or source[4:8] != b"ftyp":
            raise InvalidImage("Choose a valid MP4 or MOV up to 24 MiB.")
        with TemporaryDirectory() as directory:
            path = Path(directory) / "source.mp4"
            path.write_bytes(source)
            output = Path(directory) / "clip.mp4"
            result = subprocess.run(
                [
                    ffmpeg,
                    "-nostdin",
                    "-v",
                    "error",
                    "-protocol_whitelist",
                    "file",
                    "-f",
                    "mov",
                    "-i",
                    str(path),
                    "-map",
                    "0:v:0",
                    "-an",
                    "-map_metadata",
                    "-1",
                    "-vf",
                    "fps=24,scale=1024:1024:force_original_aspect_ratio=decrease:force_divisible_by=2",
                    "-frames:v",
                    "361",
                    "-c:v",
                    "libx264",
                    "-pix_fmt",
                    "yuv420p",
                    "-crf",
                    "18",
                    "-progress",
                    "pipe:1",
                    str(output),
                ],
                check=True,
                timeout=45,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
            )
            count = max(
                int(line[6:]) for line in result.stdout.splitlines() if line.startswith(b"frame=")
            )
            if not 48 <= count <= 360:
                raise InvalidImage("Choose a source clip between 2 and 15 seconds.")
            return output.read_bytes()
    except InvalidImage:
        raise
    except (ValueError, OSError, subprocess.SubprocessError):
        raise InvalidImage(
            "Could not decode the source video. Choose a playable MP4 or MOV."
        ) from None
