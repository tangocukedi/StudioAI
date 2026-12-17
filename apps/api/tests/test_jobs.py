from collections.abc import Mapping
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from uuid import UUID

import pytest
from alembic import command
from alembic.config import Config
from fastapi.testclient import TestClient

from apps.api.cloud import GenerationFailed, Rejected, Uncertain
from apps.api.database import Jobs, database_engine, utc_now
from apps.api.main import create_app
from inference.r2 import image_key


class Runner:
    def __init__(self) -> None:
        self.calls = 0
        self.checks = 0
        self.submit_error: Exception | None = None
        self.result: Mapping[str, object] | Exception | None = None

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
        self.calls += 1
        if self.submit_error:
            raise self.submit_error
        return f"fc-{job_id}"

    def poll(self, call_id: str) -> Mapping[str, object] | None:
        self.checks += 1
        if isinstance(self.result, Exception):
            raise self.result
        return self.result


class Storage:
    def __init__(self) -> None:
        self.records: dict[UUID, Mapping[str, object]] = {}
        self.deletions: list[UUID] = []

    def completion(self, job_id: UUID) -> Mapping[str, object] | None:
        return self.records.get(job_id)

    def presign(self, job_id: UUID, *, download: bool = False) -> str:
        suffix = "&download=true" if download else ""
        return f"https://example.invalid/{image_key(job_id)}?signature=test{suffix}"

    def delete(self, job_id: UUID) -> None:
        self.deletions.append(job_id)


@pytest.fixture
def database(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> str:
    url = f"sqlite:///{tmp_path / 'jobs.db'}"
    monkeypatch.setenv("DATABASE_URL", url)
    command.upgrade(Config("alembic.ini"), "head")
    command.check(Config("alembic.ini"))
    return url


def client(
    database: str, runner: Runner, storage: Storage, *, enabled: bool = True, limit: int = 4
) -> TestClient:
    return TestClient(
        create_app(database, runner, storage, cloud_enabled=enabled, active_limit=limit),
        base_url="http://localhost",
    )


def submit(api: TestClient, key: str = "request-1", prompt: str = "blue mug") -> UUID:
    response = api.post(
        "/api/jobs", json={"prompt": prompt, "seed": 42}, headers={"Idempotency-Key": key}
    )
    assert response.status_code == 202
    return UUID(response.json()["id"])


def metadata(job_id: UUID) -> dict[str, object]:
    return {
        "job_id": str(job_id),
        "completed_at": utc_now(),
        "model": "fixture",
        "model_revision": "a" * 40,
        "base_revision": "b" * 40,
        "variant": "gguf",
        "width": 768,
        "height": 1152,
        "seed": 42,
        "steps": 35,
        "true_cfg_scale": 5,
        "gpu_name": "L4",
        "inference_seconds": 10.5,
        "load_seconds": 2,
    }


def test_polls_and_completes_after_restart(database: str) -> None:
    runner, storage = Runner(), Storage()
    api = client(database, runner, storage)
    job_id = submit(api)
    assert submit(api) == job_id
    submit(api, "request-2")
    assert runner.calls == 2
    assert runner.checks == 0

    runner.result = {**metadata(job_id), "object_key": image_key(job_id)}
    restarted = client(database, runner, storage)
    assert len(restarted.get("/api/jobs").json()) == 2
    detail = restarted.get(f"/api/jobs/{job_id}").json()
    assert detail["status"] == "COMPLETED"
    assert detail["inferenceDurationMs"] == 10500
    assert runner.checks == 1
    link = restarted.get(f"/api/jobs/{job_id}/image-url")
    assert link.headers["cache-control"] == "no-store"
    assert "signature=test" in link.json()["imageUrl"]
    download = restarted.get(f"/api/jobs/{job_id}/image-url?download=true")
    assert "&download=true" in download.json()["imageUrl"]
    assert "signature" not in restarted.get(f"/api/jobs/{job_id}").text
    assert runner.checks == 1
    assert restarted.delete(f"/api/jobs/{job_id}").status_code == 204
    assert storage.deletions == [job_id]
    assert restarted.get(f"/api/jobs/{job_id}").status_code == 404
    assert (
        restarted.post(
            "/api/jobs",
            json={"prompt": "blue mug", "seed": 42},
            headers={"Idempotency-Key": "request-1"},
        ).status_code
        == 409
    )


def test_ambiguous_submission_reconciles_without_resubmitting(database: str) -> None:
    runner, storage = Runner(), Storage()
    runner.submit_error = Uncertain()
    api = client(database, runner, storage)
    job_id = submit(api)
    assert api.get("/api/jobs").json()[0]["status"] == "UNKNOWN"
    assert submit(api) == job_id
    storage.records[job_id] = metadata(job_id)
    assert api.get(f"/api/jobs/{job_id}").json()["status"] == "COMPLETED"
    assert runner.calls == 1
    assert runner.checks == 0


@pytest.mark.parametrize("result", [Uncertain(), GenerationFailed()])
def test_recovers_durable_upload_when_modal_result_is_unavailable(
    database: str, result: Exception
) -> None:
    runner, storage = Runner(), Storage()
    api = client(database, runner, storage)
    job_id = submit(api)
    runner.result = result
    storage.records[job_id] = metadata(job_id)
    assert api.get(f"/api/jobs/{job_id}").json()["status"] == "COMPLETED"


def test_terminal_failure_and_explicit_rejection(database: str) -> None:
    runner, storage = Runner(), Storage()
    api = client(database, runner, storage)
    job_id = submit(api)
    runner.result = GenerationFailed()
    assert api.get(f"/api/jobs/{job_id}").json()["status"] == "FAILED"
    runner.submit_error = Rejected()
    rejected_id = submit(api, "request-2")
    assert api.get(f"/api/jobs/{rejected_id}").json()["status"] == "FAILED"


def test_lost_acknowledgment_reconciles_stale_reservation(database: str) -> None:
    runner, storage = Runner(), Storage()
    api = client(database, runner, storage)
    job_id = submit(api)
    jobs = Jobs(database_engine(database))
    job = jobs.get(str(job_id))
    assert job is not None
    jobs.change(
        job,
        {
            "status": "SUBMITTING",
            "modal_call_id": None,
            "next_check_at": "2000-01-01T00:00:00.000000+00:00",
        },
    )
    storage.records[job_id] = metadata(job_id)
    restarted = client(database, runner, storage)
    assert restarted.get(f"/api/jobs/{job_id}").json()["status"] == "COMPLETED"
    assert runner.calls == 1


def test_concurrent_duplicate_and_queue_limit(database: str) -> None:
    runner, storage = Runner(), Storage()
    api = client(database, runner, storage, limit=1)
    with ThreadPoolExecutor(max_workers=2) as pool:
        first, second = pool.map(lambda _: submit(api), range(2))
    assert first == second
    assert runner.calls == 1
    assert api.get(f"/api/jobs/{first}").headers["retry-after"] == "3"
    assert api.get(f"/api/jobs/{first}").json()["status"] == "PENDING"
    assert runner.checks == 1
    assert (
        api.post(
            "/api/jobs", json={"prompt": "another mug"}, headers={"Idempotency-Key": "request-2"}
        ).status_code
        == 429
    )
    assert (
        api.post(
            "/api/jobs",
            json={"prompt": "different payload"},
            headers={"Idempotency-Key": "request-1"},
        ).status_code
        == 409
    )


def test_cost_gate_and_browser_origin(database: str) -> None:
    runner, storage = Runner(), Storage()
    disabled = client(database, runner, storage, enabled=False)
    assert disabled.get("/api/health").json() == {"status": "ok"}
    assert (
        disabled.post(
            "/api/jobs", json={"prompt": "blue mug"}, headers={"Idempotency-Key": "a"}
        ).status_code
        == 503
    )
    enabled = client(database, runner, storage)
    assert (
        enabled.post(
            "/api/jobs",
            json={"prompt": "blue mug"},
            headers={"Idempotency-Key": "a", "Origin": "https://example.org"},
        ).status_code
        == 403
    )
    assert runner.calls == 0


def test_browser_seed_preserves_full_precision_and_idempotency(database: str) -> None:
    runner, storage = Runner(), Storage()
    api = client(database, runner, storage)
    key = {"Idempotency-Key": "full-precision-seed"}
    seed = 2**63 - 1
    original = api.post("/api/jobs", json={"prompt": "a mug", "seed": str(seed)}, headers=key)
    assert original.status_code == 202
    assert original.json()["seed"] == str(seed)
    assert original.json()["prompt"] == "a mug"
    duplicate = api.post("/api/jobs", json={"prompt": "a mug", "seed": seed}, headers=key)
    assert duplicate.status_code == 202
    assert duplicate.json()["id"] == original.json()["id"]
    assert runner.calls == 1
    overflow = api.post("/api/jobs", json={"prompt": "a mug", "seed": str(seed + 1)}, headers=key)
    assert overflow.status_code == 422


def test_startup_rejects_an_unmigrated_database(tmp_path: Path) -> None:
    runner, storage = Runner(), Storage()
    url = f"sqlite:///{tmp_path / 'unmigrated.db'}"
    with pytest.raises(RuntimeError, match="alembic upgrade head"), client(url, runner, storage):
        pytest.fail("The API started without its job table.")
    assert runner.calls == 0


def test_startup_accepts_a_migrated_database(database: str) -> None:
    with client(database, Runner(), Storage()) as api:
        assert api.get("/api/jobs").json() == []
