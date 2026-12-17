from datetime import UTC, datetime
from typing import Annotated, Literal, Self
from uuid import UUID

from pydantic import (
    BaseModel,
    ConfigDict,
    Field,
    StringConstraints,
    field_validator,
    model_validator,
)

from apps.api.attachments import ENCODED_IMAGE_LIMIT
from inference.smoke import CFG, HEIGHT, STEPS, WIDTH
from inference.video_model import DEFAULT_FRAMES, VideoFrames, VideoResolution

JobStatus = Literal["SUBMITTING", "PENDING", "COMPLETED", "FAILED", "UNKNOWN"]


MediaKind = Literal["image", "video"]


class SeededRequest(BaseModel):
    @field_validator(
        "seed", check_fields=False, mode="before", json_schema_input_type=int | str | None
    )
    @classmethod
    def parse_decimal_seed(cls, value: object) -> object:
        if isinstance(value, str):
            if not (1 <= len(value) <= 19 and value.isascii() and value.isdecimal()):
                raise ValueError("Seed must be a decimal integer between 0 and 2^63 - 1.")
            return int(value)
        return value


class GenerationRequest(SeededRequest):
    model_config = ConfigDict(extra="forbid", strict=True)

    prompt: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=4000)]
    negativePrompt: Literal[" "] = " "
    width: int = WIDTH
    height: int = HEIGHT
    steps: int = STEPS
    seed: int | None = Field(default=None, ge=0, lt=2**63)
    guidanceScale: float = CFG

    @model_validator(mode="after")
    def check_baseline(self) -> Self:
        if (self.width, self.height, self.steps, self.guidanceScale) != (WIDTH, HEIGHT, STEPS, CFG):
            raise ValueError("Use 768 × 1152, 35 steps, and guidanceScale 5.0.")
        return self


class VideoRequest(SeededRequest):
    model_config = ConfigDict(extra="forbid", strict=True)

    prompt: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=4000)]
    imageBase64: (
        Annotated[str, StringConstraints(min_length=1, max_length=ENCODED_IMAGE_LIMIT)] | None
    ) = None

    resolution: VideoResolution = "auto"
    seed: int | None = Field(default=None, ge=0, lt=2**63)
    quality: Literal["standard", "draft", "turbo"] = "standard"
    numFrames: VideoFrames = DEFAULT_FRAMES
    sourceVideoBase64: str | None = Field(default=None, min_length=1, max_length=33554432)
    swapStrength: float | None = Field(default=None, ge=0.1, le=1, allow_inf_nan=False)

    @model_validator(mode="after")
    def validate_swap(self) -> Self:
        if self.sourceVideoBase64 is not None:
            if self.imageBase64 is None or self.swapStrength is None:
                raise ValueError("Character Swap requires both references and a strength.")
        elif self.swapStrength is not None:
            raise ValueError("Character Swap requires a source video.")
        return self


class MediaCompletion(BaseModel):
    job_id: UUID
    completed_at: datetime
    model: str
    model_revision: str
    seed: int
    inference_seconds: float = Field(ge=0, allow_inf_nan=False)

    @model_validator(mode="after")
    def check_timestamp(self) -> Self:
        if self.completed_at.tzinfo is None:
            raise ValueError("Completion timestamp must include a timezone.")
        self.completed_at = self.completed_at.astimezone(UTC)
        return self


class VideoMetrics(BaseModel):
    gpu: str | None = None
    width: int | None = None
    height: int | None = None
    steps: int | None = None
    peak_cuda_bytes: int | None = None
    peak_cuda_reserved_bytes: int | None = None
    process_peak_rss_bytes: int | None = None
    load_seconds: float | None = None


class VideoCompletion(MediaCompletion, VideoMetrics):
    pass


class Completion(MediaCompletion):
    base_revision: str
    variant: str
    width: int
    height: int
    steps: int
    true_cfg_scale: float
    gpu_name: str
    load_seconds: float = Field(ge=0, allow_inf_nan=False)


class JobView(BaseModel):
    id: UUID
    prompt: str
    seed: str
    status: JobStatus
    createdAt: datetime
    updatedAt: datetime
    completedAt: datetime | None
    objectKey: str | None
    videoMetrics: VideoMetrics | None = None
    resolution: str | None
    quality: str | None
    swapStrength: float | None
    numFrames: int | None
    inferenceDurationMs: int | None
    error: str | None


class ImageLink(BaseModel):
    imageUrl: str
    expiresInSeconds: int


class VideoLink(BaseModel):
    videoUrl: str
    expiresInSeconds: int
