from collections.abc import Mapping
from datetime import UTC, datetime
from typing import Any

from sqlalchemy import JSON, Engine, String, create_engine, event, func, select, update
from sqlalchemy.orm import DeclarativeBase, Mapped, Session, mapped_column

from apps.api.schemas import JobStatus, MediaKind


def utc_now() -> str:
    return datetime.now(UTC).isoformat(timespec="microseconds")


class Base(DeclarativeBase):
    pass


class Job(Base):
    __tablename__ = "generation_jobs"

    id: Mapped[str] = mapped_column(primary_key=True)
    idempotency_key: Mapped[str] = mapped_column(String(128), unique=True)
    kind: Mapped[MediaKind] = mapped_column(String(5), server_default="image")
    resolution: Mapped[str | None]
    quality: Mapped[str | None]
    swap_strength: Mapped[float | None]
    num_frames: Mapped[int | None]
    request_hash: Mapped[str]
    prompt: Mapped[str]
    seed: Mapped[int]
    status: Mapped[JobStatus] = mapped_column(String(12), index=True)
    modal_call_id: Mapped[str | None] = mapped_column(unique=True)
    created_at: Mapped[str] = mapped_column(index=True)
    updated_at: Mapped[str]
    next_check_at: Mapped[str]
    object_key: Mapped[str | None]
    completion: Mapped[dict[str, Any] | None] = mapped_column(JSON)
    error: Mapped[str | None]
    deleted_at: Mapped[str | None]


def database_engine(url: str) -> Engine:
    engine = create_engine(url, connect_args={"timeout": 5})
    if engine.dialect.name != "sqlite":
        raise ValueError("The job database must use SQLite.")

    @event.listens_for(engine, "connect")
    def disable_legacy_transactions(connection: Any, _: Any) -> None:
        connection.autocommit = False

    return engine


class Jobs:
    def __init__(self, engine: Engine) -> None:
        self.engine = engine

    def reserve(self, job: Job, active_limit: int) -> tuple[Job | None, bool]:
        with Session(self.engine, expire_on_commit=False) as session:
            # Reserve SQLite's writer lock before checking the key and queue limit.
            # This no-op UPDATE also works with modern SQLite transaction control.
            session.execute(update(Job).where(Job.id == job.id).values(updated_at=job.updated_at))
            existing = session.scalar(select(Job).where(Job.idempotency_key == job.idempotency_key))
            if existing is not None:
                return existing, False
            session.execute(
                update(Job)
                .where(Job.status == "SUBMITTING", Job.next_check_at <= job.created_at)
                .values(
                    status="UNKNOWN",
                    error="Submission could not be confirmed.",
                    updated_at=job.created_at,
                )
            )
            active = session.scalar(
                select(func.count())
                .select_from(Job)
                .where(Job.status.in_(("SUBMITTING", "PENDING")))
            )
            if active is not None and active >= active_limit:
                session.commit()
                return None, False
            session.add(job)
            session.commit()
            return job, True

    def get(self, job_id: str) -> Job | None:
        with Session(self.engine) as session:
            job = session.get(Job, job_id)
            return job if job is not None and job.deleted_at is None else None

    def history(self, offset: int, limit: int, kind: MediaKind = "image") -> list[Job]:
        with Session(self.engine) as session:
            return list(
                session.scalars(
                    select(Job)
                    .where(Job.deleted_at.is_(None), Job.kind == kind)
                    .order_by(Job.created_at.desc(), Job.id.desc())
                    .offset(offset)
                    .limit(limit)
                )
            )

    def change(self, job: Job, values: Mapping[str, Any]) -> bool:
        with Session(self.engine) as session:
            changed = session.scalar(
                update(Job)
                .where(Job.id == job.id, Job.updated_at == job.updated_at, Job.deleted_at.is_(None))
                .values(**values, updated_at=utc_now())
                .returning(Job.id)
            )
            session.commit()
            return changed is not None

    def acknowledge(self, job_id: str, values: Mapping[str, Any]) -> None:
        with Session(self.engine) as session:
            session.execute(
                update(Job)
                .where(
                    Job.id == job_id,
                    Job.status.in_(("SUBMITTING", "UNKNOWN")),
                    Job.modal_call_id.is_(None),
                )
                .values(**values, updated_at=utc_now())
            )
            session.commit()
