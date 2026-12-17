import os
from collections.abc import Mapping
from typing import Protocol
from uuid import UUID

import modal
from botocore.exceptions import BotoCoreError, ClientError
from modal import exception

from apps.api.schemas import MediaKind
from inference.r2 import R2_ENV, R2Storage, image_key, video_key
from inference.video_model import APP_NAME as VIDEO_APP
from inference.video_model import DEFAULT_FRAMES


class Uncertain(Exception):
    """The operation's outcome cannot be confirmed."""


class Rejected(Exception):
    """Modal explicitly rejected the submission."""


class GenerationFailed(Exception):
    """Modal returned a terminal execution failure."""


class JobRunner(Protocol):
    def submit(
        self,
        job_id: UUID,
        prompt: str,
        seed: int,
        frame: bytes | None = None,
        num_frames: int | None = None,
        *,
        quality: str = "standard",
        resolution: str = "auto",
        source: bytes | None = None,
        strength: float | None = None,
    ) -> str: ...
    def poll(self, call_id: str) -> Mapping[str, object] | None: ...


class Images(Protocol):
    def completion(self, job_id: UUID) -> Mapping[str, object] | None: ...
    def presign(self, job_id: UUID, *, download: bool = False) -> str: ...
    def delete(self, job_id: UUID) -> None: ...


class ModalRunner:
    def __init__(self, kind: MediaKind = "image") -> None:
        self.kind = kind

    def submit(
        self,
        job_id: UUID,
        prompt: str,
        seed: int,
        frame: bytes | None = None,
        num_frames: int | None = None,
        *,
        quality: str = "standard",
        resolution: str = "auto",
        source: bytes | None = None,
        strength: float | None = None,
    ) -> str:
        secret_name = os.getenv("MODAL_R2_SECRET_NAME")
        if not secret_name:
            raise Rejected("The Modal R2 secret name is missing.")
        app_name = os.getenv("MODAL_APP_NAME", "qwen-image-poc")
        try:
            worker = (
                modal.Cls.from_name(VIDEO_APP, "VideoInference")
                if self.kind == "video"
                else modal.Cls.from_name(app_name, "Inference")
            )
            secret = modal.Secret.from_name(secret_name, required_keys=list(R2_ENV))
            configured = worker.with_options(secrets=[secret])
            if self.kind == "video" and (
                source is not None or quality != "standard" or resolution != "auto"
            ):
                instance = configured(character_swap=source is not None, turbo=quality == "turbo")
                return str(
                    instance.generate_to_r2.spawn(
                        job_id,
                        prompt,
                        seed,
                        frame,
                        num_frames,
                        source,
                        strength if strength is not None else 1.0,
                        quality,
                        **({"resolution": resolution} if resolution != "auto" else {}),
                    ).object_id
                )
            method = configured().generate_to_r2
            call: modal.FunctionCall[object] = (
                method.spawn(job_id, prompt, seed, frame, num_frames or DEFAULT_FRAMES)
                if self.kind == "video"
                else method.spawn(job_id, prompt, seed)
            )
            return call.object_id
        except (exception.AuthError, exception.PermissionDeniedError, exception.NotFoundError):
            raise Rejected("Modal rejected the submission.") from None
        except Exception:
            raise Uncertain("Modal submission could not be confirmed.") from None

    def poll(self, call_id: str) -> Mapping[str, object] | None:
        try:
            result = modal.FunctionCall.from_id(call_id).get(timeout=0)
        except (exception.OutputExpiredError, exception.NotFoundError):
            raise Uncertain("The Modal result is unavailable.") from None
        except (exception.FunctionTimeoutError, exception.RemoteError):
            raise GenerationFailed("Modal reported a terminal failure.") from None
        except TimeoutError:
            return None
        except exception.Error:
            raise Uncertain("The Modal result could not be checked.") from None
        except Exception:
            # Modal re-raises worker exceptions when it can deserialize them.
            raise GenerationFailed("The generation worker failed.") from None
        if not isinstance(result, dict):
            raise Uncertain("The Modal result has an unexpected format.")
        return result


class R2Images:
    def __init__(self, kind: MediaKind = "image") -> None:
        self.key = video_key if kind == "video" else image_key
        self.content_type = "video/mp4" if kind == "video" else "image/png"

    def completion(self, job_id: UUID) -> Mapping[str, object] | None:
        try:
            storage = R2Storage.from_env()
            object_info = storage.client.head_object(Bucket=storage.bucket, Key=self.key(job_id))
        except ClientError as error:
            if error.response["ResponseMetadata"].get("HTTPStatusCode") == 404:
                return None
            raise Uncertain("R2 object lookup failed.") from None
        except (BotoCoreError, ValueError):
            raise Uncertain("R2 object lookup could not be confirmed.") from None
        if object_info.get("ContentType") != self.content_type or not object_info.get(
            "Metadata", {}
        ).get("sha256"):
            raise Uncertain("R2 object has incomplete object metadata.")
        return object_info.get("Metadata")

    def presign(self, job_id: UUID, *, download: bool = False) -> str:
        return R2Storage.from_env().presign(self.key(job_id), download=download)

    def delete(self, job_id: UUID) -> None:
        storage = R2Storage.from_env()
        storage.client.delete_object(Bucket=storage.bucket, Key=self.key(job_id))
