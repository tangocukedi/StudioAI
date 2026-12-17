import base64
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
from unittest.mock import MagicMock
from uuid import UUID

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from apps.api.cloud import Rejected, Uncertain
from apps.api.database import utc_now
from apps.api.main import create_app
from apps.api.tests.test_jobs import Runner, Storage
from apps.api.tests.test_jobs import database as database
from inference.r2 import video_key
from inference.video_model import MODEL_ID, REVISION


@pytest.mark.parametrize("first_frame", [False, True])
def test_submit_and_recover_video_after_restart(database: str, first_frame: bool) -> None:
    runner, videos = MagicMock(spec=Runner), MagicMock(spec=Storage)

    def api() -> TestClient:
        return TestClient(
            create_app(
                database,
                Runner(),
                Storage(),
                cloud_enabled=True,
                video_enabled=True,
                video_runner=runner,
                videos=videos,
            ),
            base_url="http://localhost",
        )

    payload: dict[str, object] = {"prompt": "Steam rising from a mug"}
    if first_frame:
        payload["numFrames"] = 345
    if first_frame:
        with BytesIO() as buf:
            Image.new("RGB", (32, 32)).save(buf, "PNG")
            payload["imageBase64"] = base64.b64encode(buf.getvalue()).decode()
    runner.submit.return_value = "fc-fixture"
    key = {"Idempotency-Key": "clip-1", "X-Confirmed-Video-Cents": "696" if first_frame else "250"}
    with api() as client:
        response = client.post("/api/videos", json=payload, headers=key)
        assert response.status_code == 202
        job = response.json()
        job_id = UUID(job["id"])
        assert job["status"] == "PENDING"
        assert client.post("/api/videos", json=payload, headers=key).json()["id"] == job["id"]
        assert runner.submit.call_count == 1
        frame, frames = runner.submit.call_args.args[-2:]
        assert frames == job["numFrames"] == (345 if first_frame else 124)
        assert (
            client.post("/api/videos", json={**payload, "numFrames": 192}, headers=key).status_code
            == 409
        )
        assert (
            client.post("/api/videos", json={**payload, "numFrames": 360}, headers=key).status_code
            == 422
        )
        if first_frame:
            with Image.open(BytesIO(frame)) as normalized:
                assert normalized.format == "JPEG"
        else:
            assert frame is None
    with api() as restarted:
        assert restarted.get("/api/jobs").json() == []
        assert restarted.get("/api/jobs?kind=video").json()[0]["id"] == job["id"]
        record = {
            "job_id": str(job_id),
            "model": MODEL_ID,
            "model_revision": REVISION,
            "seed": job["seed"],
            "completed_at": utc_now(),
            "inference_seconds": 12,
        }
        # A missing Modal result can be reconciled against the private MP4.
        runner.poll.side_effect = Uncertain()
        videos.completion.return_value = record
        url = f"/api/jobs/{job_id}"
        detail = restarted.get(url).json()
        assert detail["numFrames"] == frames
        assert detail["status"] == "COMPLETED" and detail["objectKey"] == video_key(job_id)
        assert restarted.get(f"{url}/image-url").status_code == 409
        videos.presign.return_value = "https://fixture.invalid/clip.mp4"
        link = restarted.get(f"{url}/video-url?download=true")
        assert link.json()["videoUrl"] == videos.presign.return_value
        assert link.headers["cache-control"] == "no-store"
        videos.presign.assert_called_once_with(job_id, download=True)
        assert restarted.delete(url).status_code == 204
        videos.delete.assert_called_once_with(job_id)
        assert restarted.get("/api/videos/budget").json()["spentCents"] == int(
            key["X-Confirmed-Video-Cents"]
        )


def test_video_cost_gate_and_invalid_frame(database: str) -> None:
    runner = MagicMock(spec=Runner)
    key = {"Idempotency-Key": "clip-1"}
    for enabled, code in [(False, 503), (True, 422)]:
        with TestClient(
            create_app(
                database,
                Runner(),
                Storage(),
                cloud_enabled=True,
                video_enabled=enabled,
                video_runner=runner,
            ),
            base_url="http://localhost",
        ) as client:
            assert client.get("/api/videos/config").json() == {"enabled": enabled, "turbo": False}
            payload = {"prompt": "A pan", "imageBase64": "ZmFrZQ=="}
            assert client.post("/api/videos", json=payload, headers=key).status_code == code
            assert (
                client.post(
                    "/api/videos",
                    json=payload,
                    headers={**key, "Origin": "https://elsewhere.invalid"},
                ).status_code
                == 403
            )
    runner.submit.assert_not_called()


def test_character_swap_inputs_and_replay(database: str, monkeypatch: pytest.MonkeyPatch) -> None:
    runner = MagicMock(spec=Runner)
    runner.submit.return_value = "fc-swap"
    with BytesIO() as buf:
        Image.new("RGB", (32, 32)).save(buf, "PNG")
        image = base64.b64encode(buf.getvalue()).decode()
    payload = {
        "prompt": "The dancer",
        "sourceVideoBase64": "Y2xpcA==",
        "imageBase64": image,
        "swapStrength": 0.8,
    }
    headers = {"Idempotency-Key": "character-swap", "X-Confirmed-Video-Cents": "250"}
    with TestClient(
        create_app(
            database,
            Runner(),
            Storage(),
            cloud_enabled=True,
            video_enabled=True,
            video_runner=runner,
        ),
        base_url="http://localhost",
    ) as client:
        for invalid in (
            {"imageBase64": None},
            {"swapStrength": 2},
            {"sourceVideoBase64": None},
            {},
        ):
            assert (
                client.post("/api/videos", json={**payload, **invalid}, headers=headers).status_code
                == 422
            )
        runner.submit.assert_not_called()
        monkeypatch.setattr("apps.api.jobs.normalize_video", lambda encoded: b"clip")
        first = client.post("/api/videos", json=payload, headers=headers)
        assert first.status_code == 202
        assert first.json()["swapStrength"] == 0.8
        assert runner.submit.call_args.kwargs == {
            "source": b"clip",
            "strength": 0.8,
            "quality": "standard",
        }
        assert (
            client.post("/api/videos", json=payload, headers=headers).json()["id"]
            == first.json()["id"]
        )
        changed = {**payload, "swapStrength": 1.0}
        assert client.post("/api/videos", json=changed, headers=headers).status_code == 409
        runner.submit.assert_called_once()


@pytest.mark.parametrize("quality", ["draft", "turbo"])
def test_video_quality(database: str, quality: str) -> None:
    runner = MagicMock(spec=Runner)
    runner.submit.return_value = "fc-preview"
    headers = {"Idempotency-Key": "quality", "X-Confirmed-Video-Cents": "150"}
    payload = {"prompt": "Paper boat", "quality": quality}
    for enabled in (False, True):
        with TestClient(
            create_app(
                database,
                Runner(),
                Storage(),
                cloud_enabled=True,
                video_enabled=True,
                turbo_enabled=enabled,
                video_runner=runner,
            ),
            base_url="http://localhost",
        ) as client:
            result = client.post("/api/videos", json=payload, headers=headers)
            if quality == "turbo" and not enabled:
                assert result.status_code == 503
                runner.submit.assert_not_called()
                continue
            assert result.status_code == 202
            assert runner.submit.call_args.kwargs["quality"] == quality
            assert client.get("/api/jobs?kind=video").json()[0]["quality"] == quality
            assert (
                client.post(
                    "/api/videos", json={"prompt": "Paper boat"}, headers=headers
                ).status_code
                == 409
            )
            assert (
                client.post(
                    "/api/videos", json={**payload, "quality": "fastest"}, headers=headers
                ).status_code
                == 422
            )
            runner.submit.assert_called_once()


def test_video_budget_race_and_replay(database: str) -> None:
    runner = MagicMock(spec=Runner)
    runner.submit.return_value = "fc-fixture"
    app = create_app(
        database,
        Runner(),
        Storage(),
        cloud_enabled=True,
        video_enabled=True,
        video_runner=runner,
        videos=Storage(),
        turbo_enabled=True,
    )
    with TestClient(app, base_url="http://localhost") as client:
        url = "/api/videos/budget"
        assert (
            client.put(
                url, params={"limitCents": 100}, headers={"Origin": "https://example.org"}
            ).status_code
            == 403
        )
        assert client.get(url).json()["limitCents"] == 1200
        assert client.put(url, params={"limitCents": 100}).status_code == 200

        def submit(key: str) -> int:
            return client.post(
                "/api/videos",
                headers={"Idempotency-Key": key},
                json={"prompt": "A bird", "quality": "turbo"},
            ).status_code

        keys = ["race-one", "race-two"]
        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(submit, keys))
        assert sorted(results) == [202, 409]
        assert client.put(url, params={"limitCents": 0}).json()["spentCents"] == 100
        assert submit(keys[results.index(202)]) == 202
        runner.submit.assert_called_once()


def test_video_budget_confirmation_and_rejection(database: str) -> None:
    runner = MagicMock(spec=Runner)
    runner.submit.side_effect = [Rejected(), Uncertain()]
    app = create_app(
        database,
        Runner(),
        Storage(),
        cloud_enabled=True,
        video_enabled=True,
        video_runner=runner,
        videos=Storage(),
    )
    with TestClient(app, base_url="http://localhost") as client:
        payload = {"prompt": "A bird", "quality": "draft"}
        headers = {"Idempotency-Key": "review-job"}
        for cents in ("", "149"):
            headers["X-Confirmed-Video-Cents"] = cents
            assert client.post("/api/videos", json=payload, headers=headers).status_code == 409
        runner.submit.assert_not_called()
        headers["X-Confirmed-Video-Cents"] = "150"
        assert (
            client.post("/api/videos", json=payload, headers=headers).json()["status"] == "FAILED"
        )
        assert client.get("/api/videos/budget").json()["spentCents"] == 0
        headers["Idempotency-Key"] = "unknown-job"
        assert (
            client.post("/api/videos", json=payload, headers=headers).json()["status"] == "UNKNOWN"
        )
        assert client.get("/api/videos/budget").json()["spentCents"] == 150
