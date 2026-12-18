# Implementation roadmap

## Milestone 1 · Model inference proof of concept

**Status on 2026-11-29:** The CPU cache and L4 smoke test passed. The PNG was retrieved and verified locally.

| Work | Evidence and status |
| --- | --- |
| Model and runtime selection | Confirmed both immutable revisions, exact component list, GGUF support, dependency resolution and published memory evidence. See the [baseline decision](decisions/0001-qwen-gguf-baseline.md). |
| Cache and inference | Implemented CPU-only preparation, revision-specific persistent Volume cache, offline GPU initialization, CLI PNG retrieval and phase measurements. See [architecture](architecture.md). |
| Local verification | 15 CPU-only tests passed. Ruff lint and format checks, strict mypy and frozen lock consistency passed. A frozen Linux x86-64 GPU installation dry run succeeded. Both Modal CLI entry points parsed locally. ML imports are Linux-only and the worker unit test uses doubles. |
| Live acceptance | The CPU app completed and an independent Volume listing confirmed `READY` and the 5,212,543,776-byte GGUF after shutdown. Preparation checked all components and verified the GGUF checksum. The L4 app loaded the cached pipeline, generated and returned the image, then shut down. |

### Estimates

The baseline targets one L4 at $0.000222 per allocated second. For illustration, ten allocated GPU minutes cost about $0.133 GPU-only. The worker also requests 48 GiB of host memory, about $0.064 for those same ten minutes at $0.00000222/GiB-second. CPU, builds, preparation, storage and account allowances affect the final charge. Cold initialization and idle time can contribute to billed duration. These figures use a hypothetical duration. Actual allocation can exceed ten minutes. The payload occupies about 22.46 GiB before cache metadata. [Modal pricing](https://modal.com/pricing)

### Observed runs

The CPU cache run recovered from a transient client heartbeat timeout and completed with zero tasks remaining.

The L4 smoke run generated a 768 × 1152 PNG in 35 steps. The image decoded locally as RGBA and passed visual inspection. Logs showed about 11 seconds for pipeline component loading and 140 seconds for denoising. These timings exclude transformer initialization, prompt encoding and VAE decoding. Full phase timings and peak CUDA memory remain unverified.

The initial L4 invocation stopped before worker startup. Cache preparation completed on CPU, and a later L4 run succeeded after waiting for capacity. Setup and execution commands are in the [setup guide](../README.md). Further billable work requires explicit approval.

## Milestone 2 · Cloudflare R2 integration

**Complete.** Live L4 generation, R2 upload and signed PNG retrieval passed. R2 denied the anonymous read during verification.

The worker uploads directly to R2 using a deterministic job key. Conditional writes protect existing objects, and transient storage retries stay inside the upload path. The local integration tests cover upload parameters, duplicate writes, a permission failure, expiration signing, and private download handling. The CLI signs downloads locally and the worker reads credentials from a Modal Secret.

The first R2 smoke attempt failed during Modal worker startup. The client registered a Secret dependency based on a local environment variable that the worker could not see during import. The CLI now attaches the Secret to the R2 invocation using Modal's runtime options. The successful retry validated the new binding.

The retry generated and uploaded the image, completed 35 denoising steps in about 148 seconds and stopped with zero tasks. An HTTP 400 during the unsigned S3 check interrupted the download verification.

Two follow-up GETs against the same object confirmed that R2 rejected the unsigned request with an authentication-related `InvalidArgument` response and returned a valid 768 × 1152 PNG for the signed request. Regression tests cover this response and an unrelated HTTP 400.

## Milestone 3 · FastAPI and asynchronous jobs

**Status:** Complete on 2026-11-29. The local integration suite and the approved live API smoke test passed.

FastAPI, SQLite, SQLAlchemy, and Alembic support job submission, polling, history, idempotency, R2 reconciliation, signed URLs, and terminal deletion. The local integration suite uses a migrated SQLite database and simulated cloud adapters. It covers concurrent duplicate submissions, failure handling, and recovery. Follow the [setup guide](../README.md) for local operation.

In the live smoke test, the localhost API accepted a job with HTTP 202 in 0.51 seconds. SQLite preserved the job and its Modal call reference across an API restart. Polling then reached `COMPLETED`, and a signed GET returned a valid 768 × 1152 PNG. The L4 reported 9.18 seconds for model loading and 149.60 seconds for inference. The worker scaled to zero after verification.

## Milestone 4 · React frontend

**Status:** Complete on 2026-11-29. The local integration checks and the approved live browser test passed.

The React studio provides generation, asynchronous status, paginated history, a gallery, signed preview and download, and confirmed deletion. Failed jobs can refill the form for an intentional resubmission. The UI uses the fixed Qwen baseline and retains a submission key if the API response is lost. The API returns prompts and full-precision seeds for reuse. Chat, Image and Video share one workspace toolbar that names the active model. Switching modes preserves the draft and result for each task.

The mocked UI tests cover submission and polling, reuse and confirmed deletion, and retrying a lost response with the same key. The production build was previewed in headless Chromium at desktop and mobile widths with a local mock API.

A separate Chromium run used the Vite proxy, real FastAPI, and a migrated temporary SQLite database with simulated Modal and R2 adapters. It verified browser submission, persisted history after reload, polling through completion, image preview, attachment download, and the gallery. The Vite proxy preserves the browser-facing Host header so FastAPI can validate same-origin requests.

The live browser test submitted one image job to an L4 worker. After a reload, Chromium found the persisted job, polled to completion, rendered the signed R2 preview and downloaded a valid 768 × 1152 PNG. The worker reported 9.33 seconds for model loading and 151.60 seconds for inference and scaled to zero after the test.

## Later milestones

| Milestone | Status |
| --- | --- |
| 5 · Distributed systems and message brokers | Unstarted |
| 6 · AI inference optimization | Unstarted |

## macOS studio

Studio.app now renders Chat, Image and Video with SwiftUI and AVKit. Its AppKit launcher starts FastAPI on demand. The native build is independent of the browser build and shares the checkout’s SQLite history and cloud configuration. The [README](../README.md#run-studio-as-a-macos-app) covers building the app and navigating the Swift source.

## Qwen4 chat

Chat opens first and supports text, images and multi-turn questions using AtomicChat’s Qwen4-35B-A3B-Uncensored AD-IQ4_XS build. The CPU downloader verified both pinned files in a dedicated Modal Volume. In a live test through the chat API, the L40S worker correctly identified a shape in a synthetic image and answered a follow-up about its background using conversation history. The two replies took 25.0 and 3.3 seconds from submission to observed completion, including polling. The previous chat deployment was stopped and its model Volume deleted.

## A10 benchmark · 2026-11-29

Following the benchmark, the project adopted A10 as the default image GPU. The redeploy reused the existing model cache and scaled to zero.

The A10 benchmark used cached weights and the same prompt, seed, resolution and 35 steps as the L4 baseline. The NVIDIA A10G reported 11.28 seconds for model loading, 120.57 seconds for inference and 16.38 GiB peak CUDA allocation. The call returned a valid 768 × 1152 PNG in 151.20 seconds through Modal RPC. The L4 browser test also used the API and R2, so the end-to-end timings cover different paths.

The A10's measured inference time was about 20% lower than the L4 browser run's 151.60 seconds. The A10 container started sooner in these two runs. A single run per GPU cannot establish typical scheduling wait. At the published rates, GPU and host RAM for the measured model-loading and inference phases would cost roughly $0.054 on the A10 versus $0.053 on the L4. These estimates exclude CPU, the rest of container startup, idle time, and credits. Modal reported zero running containers after the test. Per-run billing remains unverified. [Modal pricing](https://modal.com/pricing)

## Video workspace · 2026-12-04

The Video workspace supports MiniMax-H3 text-to-video and first-frame-to-video generation. Local tests cover both input paths, duplicate submission, validation, restart recovery, video history, signed links, playback wiring, and deletion. The production frontend and native launcher use the same API. The approved CPU run cached 62 files and the private A100 80 GB deployment completed one image-to-video job. The job took 870.52 seconds for inference and 948.01 seconds from SQLite reservation to recorded completion. The downloaded 768 × 1152 MP4 contains 124 H.264 frames at 24 fps and stereo AAC audio. Modal subsequently reported zero active tasks. The text-only path has local test coverage.

The native and browser Video workspaces now select the frame count per request and restore it when reusing a job. The default remains 124 frames. Longer presets have local coverage. Their GPU runtime and memory requirements on the deployed A100 remain unmeasured.

The local MP4 remained readable during follow-up verification. A subsequent Studio playback check found that R2 returned `NoSuchKey` for this completed job despite the local history entry. The cause of the missing object is unverified.

## Character Swap

Studio for macOS supports an explicit Character Swap mode with Akatz V1.5, Ref2VA, a source clip, a character image and per-job strength. Local API checks cover invalid inputs, replay and strength changes. The existing generation mode uses FL2VA.

The approved A100 80 GB test loaded the verified V1.5 adapter and generated a 124-frame 768 × 768 H.264 clip with AAC audio at strength 1.0. The worker reported 2,164.94 seconds of inference. The downloaded MP4 passed the R2 checksum check. Sampled frames showed the orange reference robot moving right as in the source, with a changed background. The synthetic R2 object was removed after verification.

## Video optimization · 2026-12-17

The same 124-frame, seed-42 synthetic robot Character Swap at strength 1.0 took 1,137.56 seconds of worker-reported inference on one H200 and 2,164.94 seconds in the earlier A100 80 GB test. The H200 output passed SHA-256 verification and contained 768 × 768 H.264 video and AAC audio. Three sampled frames showed rightward motion and the orange reference appearance. At the published GPU rates ($0.001386/s and $0.000747/s) plus 192 GiB at $0.00000222/GiB/s, the inference estimates are $2.06 and $2.54. CPU, startup, idle time, excess memory, storage and transfer are excluded. This is one sample per GPU. [Modal pricing](https://modal.com/pricing)

The video worker now defaults to H200. The Mac and browser clients expose Standard (49 model evaluations) and Draft (20). Draft has local coverage only. Turbo (8) requires the local API feature flag. The scheduler counts the terminal zero, so each mode requests one more grid point than evaluations. [H3 scheduler](https://github.com/huggingface/diffusers/blob/v0.43.0/src/diffusers/schedulers/scheduling_minimax_h3.py)

INT8 weight-only loading via TorchAO is documented for the H3 transformer and text encoder. The Ref2VA partition and combined LoRAs need separate validation. Lower weight memory alone does not lower the host memory reservation. Keep BF16 until measured peak usage and quality justify a change. [Diffusers H3 memory guide](https://github.com/huggingface/diffusers/blob/v0.43.0/docs/source/en/api/pipelines/minimax_h3.md#memory)


### 2026-12-17 — Video acceleration and billing

Both pinned LightX2V adapters passed checksum verification in the video cache. The H200 worker was deployed and Turbo enabled locally for generation and Character Swap. Removed local spending limits and estimate tracking because canceled jobs could count as full generations. Migration 0007 removes the old limit and estimates while retaining job history. Check Modal usage between approved GPU tests. Turbo subsequently ran, but the user preferred Standard for character fidelity.

### 2026-12-17 — Lower-resolution Turbo Character Swap

Local worker changes enable the Qwen3VL video pixel cap for swaps and reduce both video canvases for Turbo swaps. Checked landscape, portrait, square and wide dimensions with the pinned Diffusers canvas resolver. The 16:9 case uses about 49% fewer pixels per frame. Deployed the H200 worker and verified that Modal reported zero active tasks. No GPU test was submitted. Identity fidelity, runtime and actual cost remain unverified. Start with one short clip and check actual usage before considering longer tests.


### Independent video resolution and local HD export

Added per-job presets and optional video seeds in the Mac and browser clients. Studio for Mac can export existing clips locally at 720p or 1080p. Verified synthetic landscape, portrait and square clips with H.264 and AAC. The new worker records performance measurements. H200 remains the default. Custom resolution deployment and paid comparisons are pending.

For the next approved comparison, use the same synthetic source clip, reference, prompt, seed 42, strength 1.0, 124 frames, Standard, and 540p. Start with H200. Check identity and motion before spending credits on B200. Record actual Modal usage for each isolated run, worker load time, inference seconds, peak GPU and host memory and whether the container was cold. Use the same worker revision and memory request for both. Compare the original MP4s before local export. A separate B200 deployment uses the existing `H3_GPU_TYPE=B200` override. Restore H200 after the experiment unless a change is approved. A short benchmark cannot predict long-clip cost by simple multiplication.


### Mac video preview stability

Reproduced a playback stall using a synthetic H.264 MP4 with silent AAC audio. Core Audio reported default-output startup failures and the main thread blocked inside AVPlayer. The inline player now starts with a video-only composition and offers opt-in built-in audio. The local check in `apps/macos/tests/VideoPlaybackCheck.swift` exercises playback, sound switching when available, seeking, cleanup and invalid input. No cloud generation is required.


### SwiftUIX workspace refresh

The native Mac app uses SwiftUIX for hover feedback, search and activity indicators. Chat has editable prompt starters and reply copying. Image and Video share a responsive settings panel, a larger preview and prompt search across loaded jobs. The build script now uses Swift Package Manager and the committed dependency lockfile. API, inference and storage contracts are unchanged.
