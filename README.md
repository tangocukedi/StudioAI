# Studio

Studio opens in **Chat** for conversations with Qwen4 and optional image attachments. **Video** generates clips with MiniMax-H3, and **Image** creates PNGs with Qwen. The Qwen worker defaults to an A10. Set `MODAL_GPU_TYPE` explicitly to select a different GPU. The [roadmap](docs/roadmap.md) records the L4 baseline and the A10 benchmark.

## Local setup

From the repository root, use Python 3.12 and uv. The default environment contains the Modal client, Pillow and development tools. The Linux ML dependencies live in a separate lockfile group.

```sh
uv sync --locked --python 3.12
uv run --locked python -m pytest -q
uv run --locked ruff check inference
uv run --locked ruff format --check inference
uv run --locked mypy
uv run --locked modal run -m inference.modal_app::smoke --help
```

Defaults are in [.env.example](.env.example). To override them, copy the example to `.env`, edit the values, and add `--env-file .env` immediately after `uv run`. Run every command from the project root so Modal can locate the lockfile. The selected Hugging Face repositories allow public reads. For Modal authentication, use an existing CLI profile or authenticate interactively with `uv run modal setup`. [Modal setup](https://modal.com/docs/guide)

## Approved cloud smoke test

Obtain approval for the CPU cache setup and the 24.11 GB download before step 1, and for one billable GPU run before step 2. Each command runs an ephemeral app. Modal builds the required images, and the named Volume persists after the app exits.

1. Populate the cache on a CPU worker. Wait for successful completion.

   ```sh
   uv run --locked modal run -m inference.cache_app::download
   ```

2. Generate one 768 × 1152 image. The default prompt describes a blue ceramic mug, and the default seed is 42. The CLI creates the output directory and requires an unused filename.

   ```sh
   uv run --locked modal run -m inference.modal_app::smoke --output artifacts/smoke.png
   ```

3. Inspect the retrieved PNG. Record the CLI's JSON measurements in [docs/roadmap.md](docs/roadmap.md), along with the Modal run identifiers, termination status, and the corresponding usage from the Modal dashboard. The JSON omits prompt text. For a custom prompt, the CLI accepts `--prompt` and `--seed`. Prompt arguments may be retained in local shell history.

An interrupted download can be resumed by running the CPU command again after approval. If the GPU exhausts memory or times out, retain the failure and measurements available in Modal before deciding on another experiment. The source configures zero application retries and a single GPU type. Review Modal's invocation status before manually repeating an ambiguous run.

## Private R2 smoke test

The R2 smoke test needs a private bucket, an R2 S3 API token scoped to that bucket with object read and write access, and a Modal Secret. Obtain approval before provisioning cloud resources or running the smoke test.

1. In Cloudflare R2, use a private bucket with both the public development URL and public custom domains disabled. Create a bucket-scoped **Object Read & Write** API token and obtain its S3 access key ID and secret access key. [R2 credentials](https://developers.cloudflare.com/r2/api/tokens/) · [Public access settings](https://developers.cloudflare.com/r2/buckets/public-buckets/)
2. Put only `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, and `R2_BUCKET_NAME` into a local `.env.r2` file. Create a Modal Secret named `qwen-r2` with those same four fields using the Modal dashboard, or use the CLI below. The repository ignores `.env.r2`. [Modal Secrets](https://modal.com/docs/guide/secrets)

   ```sh
   uv run --locked modal secret create qwen-r2 --from-dotenv .env.r2
   ```

3. Once approved, run the smoke test against the existing model cache. It prints the job ID before submitting generation, verifies that unsigned S3 access is denied, then downloads and decodes the image through a five-minute presigned GET URL. The printed JSON contains the object key and measurements. For future runs, use a new output path to preserve the first result.

   ```sh
   MODAL_R2_SECRET_NAME=qwen-r2 uv run --locked --env-file .env.r2 modal run -m inference.modal_app::smoke_r2
   ```

The image remains in the private bucket under its printed key. If upload or download fails after inference, check that job key before spending on another generation. Keep signed URLs private while they are valid.

If the upload was confirmed and the local verification failed, retrieve the existing object by job ID after approving the R2 read.

```sh
uv run --locked --env-file .env.r2 python -m inference.r2_smoke JOB_ID --output artifacts/smoke-r2.png
```

[Architecture and measurement boundaries](docs/architecture.md) · [Model and dependency evidence](docs/decisions/0001-qwen-gguf-baseline.md) · [Project specification](docs/project-spec.md)

## Run Studio as a macOS app

From the repo root, build **Studio.app** with the Swift 6 toolchain from Xcode or its Command Line Tools and `uv`. Swift Package Manager fetches the pinned SwiftUIX dependency on the first build. The macOS build does not require Node or pnpm. Keep your existing `.env.r2` and Modal credentials in place.

```sh
bash apps/macos/build.sh
open artifacts/macos/Studio.app
```

After the build, double-click `artifacts/macos/Studio.app` in Finder. The app opens its own window, starts FastAPI automatically, and enables **Image** and **Chat**. Video generation reads its own enable flag from the local environment. Quit Studio to shut down the local backend. Downloads open a native save panel with Downloads selected initially.

The build is for this Mac and uses your local checkout, Python environment, and `.env.r2`. It opens the same SQLite database as the browser workflow. Rebuild after changing the Swift client or moving the checkout. Model inference still runs on Modal.

Use ⌘1, ⌘2 and ⌘3 to select Chat, Image and Video. Toggle the sidebar with ⌃⌘S in wider windows. Chat starters fill the composer for editing. Send with ⌘Return. Image and Video search filters loaded prompts locally. Load older jobs to include them in the results.

### Finding your way around the Swift client

Start with `apps/macos/WorkspaceView.swift`. A SwiftUI `View` describes the interface through its `body`, much like a React component’s render function. `@State` holds a local value, such as the selected workspace. `@StateObject` owns a model for the lifetime of the workspace container, so switching tabs preserves drafts and the current conversation. A child view observes that same model using `@ObservedObject`.

`ChatView.swift` owns the chat interaction and `GenerationView.swift` handles image and video jobs. Their models run UI updates on `@MainActor`. The async HTTP operations in `StudioAPI.swift` play the role of the browser client’s typed API functions. Swift’s `Encodable` and `Decodable` protocols translate the request and response structs to and from JSON. The original browser client remains available separately.

## Run the studio locally in a browser

Open two terminals and start both from the repository root.

### Terminal 1 · Backend

From the repo root, install the Python dependencies, apply the SQLite migration, and start FastAPI with the image and chat workers enabled. **Image** uses Qwen Image 2.1 and **Chat** uses Qwen4-35B-A3B Uncensored. This uses the existing Modal deployments and your local `.env.r2` file. If FastAPI is already running, stop it with Ctrl+C first.

```sh
uv sync --locked --python 3.12
uv run --locked --env-file .env.r2 alembic upgrade head
QWEN_API_ENABLE_CHAT=1 QWEN_API_ENABLE_CLOUD=1 MODAL_R2_SECRET_NAME=qwen-r2 \
  uv run --locked --env-file .env.r2 \
  uvicorn apps.api.main:app --host 127.0.0.1 --port 8000
```

The interactive API docs are at `http://127.0.0.1:8000/docs`. The SQLite file defaults to `qwen-jobs.db`. If you set `DATABASE_URL`, use the same value for Alembic and Uvicorn. The database stores prompts and job metadata locally.

### Terminal 2 · Frontend

Use Node 24 and the project's pinned pnpm version. If pnpm is already installed, use `pnpm install --frozen-lockfile` and `pnpm dev` in `apps/web`. Otherwise, run it through npm.

```sh
cd apps/web
npm exec --yes --package=pnpm@10.34.9 -- pnpm install --frozen-lockfile
npm exec --yes --package=pnpm@10.34.9 -- pnpm dev
```

Open `http://127.0.0.1:5173`. The dev server forwards `/api` to localhost port 8000. The blue mug shown in an empty Image workspace is a labeled sample from the Milestone 3 smoke test. Job history is loaded from SQLite through the API. To view that smoke job's saved history, point the API at `sqlite:///./artifacts/milestone-3.db` if the file exists locally.

The studio keeps its shadcn/ui component source in `apps/web/src/components/ui`. The input, textarea, label, badge, button, and Radix-backed alert dialog use the studio's Tailwind theme.

### Generate a real image

In **Image**, click **Use sample prompt**, then **Generate image**. This submits a billable GPU job. When the job completes, the preview and download load directly from R2 through short-lived signed URLs. The worker uses the GPU configured in its current Modal deployment.

If startup reports a missing SQLite job schema, rerun the migration in [Terminal 1](#terminal-1--backend) from the repository root.

Set `MODAL_APP_NAME` if you deployed the worker under a different name. If no deployment exists, obtain approval before creating one with `uv run --locked modal deploy -m inference.modal_app`.

### Frontend checks

```sh
pnpm lint
pnpm typecheck
pnpm test
pnpm build
```

### Call the API directly

Send `POST /api/jobs` with `Content-Type: application/json`, a unique `Idempotency-Key` header, and a body such as `{"prompt":"A blue ceramic mug on a wooden table","seed":42}`. The response is HTTP 202 with a job ID and a `Location` header. Reuse the same idempotency key for a retry of the same request. Read its status at `GET /api/jobs/{job_id}` and respect `Retry-After`. Use `GET /api/jobs/{job_id}/image-url` for a fresh five-minute download link. `GET /api/jobs` lists recent jobs with `limit` and `offset`. `DELETE /api/jobs/{job_id}` deletes a terminal job and its image.

The validated baseline uses 768 × 1152, 35 steps, true CFG 5.0, and a single-space negative prompt. You can omit those fields. If you omit the seed, the API chooses and persists one.

## Generate video with MiniMax-H3

Open **Video**, enter a scene description, and optionally attach a starting frame (JPEG, PNG, or WebP up to 4 MiB). Choose **Duration** (5.2, 8, 10.1, 12.3 or 14.4 seconds), then **Generate video**. Durations are rounded labels for 124, 192, 243, 294 and 345 frames at 24 fps with stereo audio. Longer clips can require more GPU memory and billed time. The worker allows up to 90 minutes per generation. Completed MP4s appear in Video history with playback and download controls. [MiniMax-H3 model card and license](https://huggingface.co/MiniMaxAI/MiniMax-H3)

Choose **Standard** for the original 49 denoising steps or **Draft** for a 20-step preview. Both use the existing H3 weights. Fewer steps can change motion, detail and character consistency. Studio records the choice with each job.

**Turbo** uses eight steps and separate [LightX2V adapters](https://huggingface.co/lightx2v/MiniMax-H3-Turbo) for generation and Character Swap. After download approval, run `uv run --locked modal run -m inference.video_cache::download_turbo` and verify completion before enabling `QWEN_API_ENABLE_TURBO=1` on the local API. Deploy the matching worker before using the new modes. The Mac launcher reads the flag from `.env.r2`. The browser API needs `alembic upgrade head` to update the job schema.

**Resolution** is independent of **Quality**. Standard always uses 49 model evaluations. For a 16:9 scene, the 480p, 540p, 720p and Native presets generate 864 × 480, 960 × 544, 1280 × 704 and 1344 × 768 respectively. Other shapes follow the reference aspect ratio rounded to the model grid. Automatic preserves the earlier behavior, using 540p for Turbo Character Swap and Native otherwise. Smaller frames can soften faces. Enter a seed to repeat a setup or leave it blank for a random seed.

After deploying the matching worker, set `QWEN_API_ENABLE_VIDEO_RESOLUTION=1` in the local API environment (`.env.r2` on Mac) and restart Studio. Until then, the selector stays on Automatic. The Mac launcher applies migration 0008 automatically. For a standalone API run `uv run --locked alembic upgrade head` first.

The Mac preview loads a temporary copy of the selected MP4 and starts silent. Choose **Play sound on built-in output** to hear the clip through the Mac’s built-in audio device when available. This bypasses the system default audio route for the preview only. Downloads retain the original audio.

On Mac, open a completed clip and choose **Download → Original MP4** or export at 720p or 1080p. FFmpeg runs locally, fits the video inside an HD frame, preserves orientation and audio, and pads the edges where needed. Square clips stay square. Exporting resizes existing pixels without regenerating detail. The private original remains unchanged. **Generation details** shows available worker measurements.

Studio submits video jobs immediately when you choose Generate. Check Modal usage for actual charges, including any compute used before cancellation.

In the Mac app, choose **Video → Character Swap**. Attach a 2–15 second MP4 or MOV up to 24 MiB and a character image up to 4 MiB. Describe who to replace, choose a duration close to the source, and start at strength 1.0. The app uses local FFmpeg to prepare the video at 24 fps without its audio. H3 generates new audio. Longer source footage is trimmed to the output duration. Reattach both files when reusing settings.

Character Swap uses [Akatz V1.5](https://huggingface.co/akatz-ai/MiniMax-H3-Character-Swap-LoRA) with H3 Ref2VA. After preparing the ordinary H3 cache, run `uv run --locked modal run -m inference.video_cache::download_swap` with approval before deploying. Install FFmpeg in the API process’s PATH or a standard Homebrew location. The adapter author’s [license and notice](https://huggingface.co/akatz-ai/MiniMax-H3-Character-Swap-LoRA/tree/main) are cached alongside the weights.

The first deployment requires approval for the model download, persistent Modal storage, and worker deployment. The BF16 transformer and text encoder alone total about 124 GB. The configured worker requests one H200 with 192 GiB of host RAM for CPU offloading. The first A100 smoke run measured 14 minutes 31 seconds of inference for a 5.2-second clip. Peak memory usage and the invoiced cost remain unverified. [Diffusers MiniMax-H3 memory guidance](https://github.com/huggingface/diffusers/blob/v0.43.0/docs/source/en/api/pipelines/minimax_h3.md#memory)

After approval, run these commands from the repository root. The first command caches the pinned components on CPU. The second deploys the private worker with zero minimum containers.

```sh
uv run --locked modal run -m inference.video_cache::download
H3_GPU_TYPE=H200 uv run --locked modal deploy -m inference.video_app
```

Set `QWEN_API_ENABLE_VIDEO=1` in the local API environment (or in `.env.r2` for Studio.app), configure the existing R2 credentials and `MODAL_R2_SECRET_NAME`, then restart the API or Studio.app. The browser setup also needs `alembic upgrade head` against its configured SQLite database. Each generation uses billable GPU time. To change the model revision, set the same full `H3_MODEL_REVISION` commit hash for both the cache command and deployment.

## Chat with Qwen4 on Modal

Use **Chat** for a conversation with Qwen4. Each question can include one image. Follow-ups include earlier questions, images, and answers from the open chat. **New chat** or a page reload clears the conversation. Questions can exceed 4,000 characters. The full exchange must fit the worker’s 8,192-token context window and the local API’s 6 MiB request limit.

The local API submits a private Modal job and the browser polls for the answer. The chat worker runs llama.cpp on one L40S and scales to zero when idle. Questions and attachments are sent to Modal for inference. The application does not write them or the answers to its job history or R2.

If you see “Chat cloud inference is disabled,” restart FastAPI with the [Terminal 1 command](#terminal-1--backend), which sets `QWEN_API_ENABLE_CHAT=1`.

The CPU downloader caches the AD-IQ4_XS model and F16 vision projector (36.33 GB total) in a dedicated Modal Volume and verifies both SHA-256 checksums. The worker uses the publisher’s pinned llama.cpp revision and an 8,192-token context. Obtain approval before running the download, deployment or GPU inference. [Model card](https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF)

```sh
uv run --locked modal run -m inference.chat_cache::download
uv run --locked modal deploy -m inference.chat_app
```

In **Chat**, enter a question and optionally attach a JPEG, PNG, or WebP up to 4 MiB. Click **Send question**. Each submission can allocate a GPU. FastAPI validates the attachment and resizes large images before inference. Keep the page open while waiting for the answer. Refreshing the browser or restarting the API discards the current answer session. [llama.cpp server](https://github.com/ggml-org/llama.cpp/blob/72a780e6a6b5e64aee96379f67765760003d7948/tools/server/README.md)
