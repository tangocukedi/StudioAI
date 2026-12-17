import os
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from typing import Annotated
from uuid import UUID

from botocore.exceptions import BotoCoreError, ClientError
from fastapi import FastAPI, Header, HTTPException, Query, Request, Response
from fastapi.concurrency import run_in_threadpool
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from sqlalchemy import inspect
from starlette.middleware.trustedhost import TrustedHostMiddleware

from apps.api.attachments import InvalidImage
from apps.api.chat import (
    ChatJobs,
    ChatNotFound,
    ChatReply,
    ChatRequest,
    ChatSubmission,
    ChatUnavailable,
)
from apps.api.cloud import Images, JobRunner, ModalRunner, R2Images
from apps.api.database import Job, Jobs, database_engine, utc_now
from apps.api.jobs import TERMINAL, DuplicateKey, JobService, QueueFull, job_view
from apps.api.schemas import (
    GenerationRequest,
    ImageLink,
    JobView,
    MediaKind,
    VideoLink,
    VideoRequest,
)
from apps.api.video_budget import CONFIRM_CENTS, ESTIMATES, BudgetExceeded, ConfirmationRequired
from inference.r2 import URL_TTL_SECONDS

IdempotencyKey = Annotated[
    str, Header(alias="Idempotency-Key", pattern=r"^[A-Za-z0-9._:-]{1,128}$")
]
STORAGE_ERRORS = (ClientError, BotoCoreError, ValueError)


def create_app(
    database_url: str,
    runner: JobRunner,
    images: Images,
    *,
    cloud_enabled: bool = False,
    chat_enabled: bool = False,
    video_enabled: bool = False,
    turbo_enabled: bool = False,
    video_runner: JobRunner | None = None,
    videos: Images | None = None,
    active_limit: int = 4,
) -> FastAPI:
    if active_limit <= 0:
        raise ValueError("The active job limit must be positive.")
    engine = database_engine(database_url)
    jobs = Jobs(engine)
    service = JobService(jobs, runner, images, active_limit)
    video_storage = videos if videos is not None else R2Images("video")
    video_service = JobService(
        jobs, video_runner or ModalRunner("video"), video_storage, active_limit
    )
    chat_jobs = ChatJobs()

    @asynccontextmanager
    async def lifespan(_: FastAPI) -> AsyncIterator[None]:
        try:
            has_job_table = await run_in_threadpool(
                lambda: (
                    inspect(engine).has_table(Job.__tablename__)
                    and any(
                        col["name"] == "estimate_cents"
                        for col in inspect(engine).get_columns(Job.__tablename__)
                    )
                )
            )
            if not has_job_table:
                raise RuntimeError(
                    "The SQLite job schema is missing. Run 'alembic upgrade head' "
                    "with the same DATABASE_URL and env file as the API."
                )
            yield
        finally:
            await run_in_threadpool(engine.dispose)

    app = FastAPI(title="Qwen Image API", lifespan=lifespan, max_body_size=6 * 1024 * 1024)
    app.add_middleware(TrustedHostMiddleware, allowed_hosts=["127.0.0.1", "localhost"])

    @app.exception_handler(RequestValidationError)
    async def invalid_request(_: Request, error: RequestValidationError) -> JSONResponse:
        return JSONResponse(
            status_code=422,
            content={
                "detail": [
                    {"loc": entry["loc"], "msg": entry["msg"], "type": entry["type"]}
                    for entry in error.errors()
                ]
            },
        )

    def find(job_id: UUID) -> Job:
        job = jobs.get(str(job_id))
        if job is None:
            raise HTTPException(404, "Job not found.")
        return job

    def require_cloud(kind: MediaKind = "image") -> None:
        if kind == "video":
            if not video_enabled:
                raise HTTPException(
                    503,
                    "Configure the MiniMax-H3 worker and set QWEN_API_ENABLE_VIDEO=1.",
                )
            return
        if not cloud_enabled:
            raise HTTPException(503, "Cloud operations are disabled.")

    def check_origin(request: Request) -> None:
        origin = request.headers.get("origin")
        if origin is not None and origin != f"{request.url.scheme}://{request.url.netloc}":
            raise HTTPException(403, "Cross-origin requests are disabled.")

    @app.get("/api/health")
    def health() -> dict[str, str]:
        return {"status": "ok"}

    @app.post("/api/chat", status_code=202)
    def chat(payload: ChatRequest, request: Request, response: Response) -> ChatSubmission:
        check_origin(request)
        if not chat_enabled:
            raise HTTPException(503, "Chat cloud inference is disabled.")
        try:
            submission = chat_jobs.submit(payload)
        except InvalidImage as error:
            raise HTTPException(422, str(error)) from None
        except ChatUnavailable as error:
            raise HTTPException(503, str(error)) from None
        response.headers["Cache-Control"] = "no-store"
        return submission

    @app.get("/api/chat/{ticket}")
    def chat_status(ticket: str, request: Request, response: Response) -> ChatReply:
        check_origin(request)
        try:
            reply = chat_jobs.poll(ticket)
        except ChatNotFound as error:
            raise HTTPException(404, str(error)) from None
        except ChatUnavailable as error:
            raise HTTPException(503, str(error)) from None
        response.headers["Cache-Control"] = "no-store"
        return reply

    def submit_generation(
        payload: GenerationRequest | VideoRequest, key: str, request: Request, response: Response
    ) -> JobView:
        check_origin(request)
        video = isinstance(payload, VideoRequest)
        require_cloud("video" if video else "image")
        if isinstance(payload, VideoRequest) and payload.quality == "turbo" and not turbo_enabled:
            raise HTTPException(503, "Turbo adapters are not enabled.")
        selected_service = video_service if video else service
        try:
            confirmed = request.headers.get("X-Confirmed-Video-Cents", "")
            amount = (
                int(confirmed)
                if confirmed.isascii() and confirmed.isdigit() and len(confirmed) <= 8
                else None
            )
            job = selected_service.submit(payload, key, amount)
        except BudgetExceeded:
            raise HTTPException(
                409, "Video budget exceeded. Refresh the estimate or edit the limit."
            ) from None
        except ConfirmationRequired:
            raise HTTPException(409, "Review and confirm the current video estimate.") from None
        except InvalidImage as error:
            raise HTTPException(422, str(error)) from None
        except DuplicateKey:
            raise HTTPException(409, "The idempotency key is already in use.") from None
        except QueueFull:
            raise HTTPException(
                429, "The job queue is full.", headers={"Retry-After": "3"}
            ) from None
        response.headers["Location"] = f"/api/jobs/{job.id}"
        return job_view(job)

    @app.post("/api/jobs", status_code=202)
    def submit(
        payload: GenerationRequest, key: IdempotencyKey, request: Request, response: Response
    ) -> JobView:
        return submit_generation(payload, key, request, response)

    @app.get("/api/videos/config")
    def video_config() -> dict[str, bool]:
        return {"enabled": video_enabled, "turbo": turbo_enabled}

    @app.get("/api/videos/budget")
    def read_budget(response: Response) -> dict[str, object]:
        response.headers["Cache-Control"] = "no-store"
        limit, spent = jobs.video_budget()
        return {
            "limitCents": limit,
            "spentCents": spent,
            "confirmCents": CONFIRM_CENTS,
            "estimates": ESTIMATES,
        }

    @app.put("/api/videos/budget")
    def update_budget(
        request: Request, limitCents: Annotated[int, Query(ge=0, le=999999)]
    ) -> dict[str, int]:
        check_origin(request)
        limit, spent = jobs.video_budget(limitCents)
        return {"limitCents": limit, "spentCents": spent}

    @app.post("/api/videos", status_code=202, max_body_size=40 * 1024 * 1024)
    def submit_video(
        payload: VideoRequest, key: IdempotencyKey, request: Request, response: Response
    ) -> JobView:
        return submit_generation(payload, key, request, response)

    @app.get("/api/jobs")
    def history(
        limit: Annotated[int, Query(ge=1, le=100)] = 20,
        offset: Annotated[int, Query(ge=0)] = 0,
        kind: MediaKind = "image",
    ) -> list[JobView]:
        return [job_view(job) for job in jobs.history(offset, limit, kind)]

    @app.get("/api/jobs/{job_id}")
    def get_job(job_id: UUID, request: Request, response: Response) -> JobView:
        check_origin(request)
        job = find(job_id)
        if job.kind == "video" and video_enabled:
            job = video_service.refresh(job)
        elif job.kind == "image" and cloud_enabled:
            job = service.refresh(job)
        if job.status not in TERMINAL:
            response.headers["Retry-After"] = "20" if job.status == "UNKNOWN" else "3"
        return job_view(job)

    def signed_url(
        job_id: UUID, kind: MediaKind, request: Request, response: Response, download: bool
    ) -> str:
        check_origin(request)
        require_cloud(kind)
        job = find(job_id)
        if job.kind != kind or job.status != "COMPLETED":
            raise HTTPException(409, f"The job has no completed {kind}.")
        storage = video_storage if kind == "video" else images
        try:
            url = storage.presign(job_id, download=download)
        except STORAGE_ERRORS:
            raise HTTPException(502, f"The {kind} URL could not be signed.") from None
        response.headers["Cache-Control"] = "no-store"
        return url

    @app.get("/api/jobs/{job_id}/image-url")
    def image_url(
        job_id: UUID, request: Request, response: Response, download: bool = False
    ) -> ImageLink:
        return ImageLink(
            imageUrl=signed_url(job_id, "image", request, response, download),
            expiresInSeconds=URL_TTL_SECONDS,
        )

    @app.get("/api/jobs/{job_id}/video-url")
    def video_url(
        job_id: UUID, request: Request, response: Response, download: bool = False
    ) -> VideoLink:
        return VideoLink(
            videoUrl=signed_url(job_id, "video", request, response, download),
            expiresInSeconds=URL_TTL_SECONDS,
        )

    @app.delete("/api/jobs/{job_id}", status_code=204)
    def delete_job(job_id: UUID, request: Request) -> Response:
        check_origin(request)
        job = find(job_id)
        require_cloud(job.kind)
        if job.status not in TERMINAL:
            raise HTTPException(409, "Only terminal jobs can be deleted.")
        if job.object_key:
            try:
                storage = video_storage if job.kind == "video" else images
                storage.delete(job_id)
            except STORAGE_ERRORS:
                raise HTTPException(502, "Media deletion could not be confirmed.") from None
        jobs.change(job, {"deleted_at": utc_now()})
        return Response(status_code=204)

    return app


app = create_app(
    os.getenv("DATABASE_URL", "sqlite:///./qwen-jobs.db"),
    ModalRunner(),
    R2Images(),
    cloud_enabled=os.getenv("QWEN_API_ENABLE_CLOUD") == "1",
    turbo_enabled=os.getenv("QWEN_API_ENABLE_TURBO") == "1",
    video_enabled=os.getenv("QWEN_API_ENABLE_VIDEO") == "1",
    chat_enabled=os.getenv("QWEN_API_ENABLE_CHAT") == "1",
)
