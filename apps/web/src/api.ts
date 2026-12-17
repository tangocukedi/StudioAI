const statuses = ["SUBMITTING", "PENDING", "UNKNOWN", "COMPLETED", "FAILED"] as const;
export type Status = (typeof statuses)[number];

export interface Job {
  id: string;
  prompt: string;
  seed: string;
  status: Status;
  createdAt: string;
  updatedAt: string;
  completedAt: string | null;
  objectKey: string | null;
  quality?: VideoQuality | null;
  numFrames?: number | null;
  inferenceDurationMs: number | null;
  error: string | null;
}

export interface Draft {
  prompt: string;
  seed: string;
}

export type MediaKind = "image" | "video";
export type VideoQuality = "standard" | "draft" | "turbo";
export interface VideoDraft {
  quality?: VideoQuality;
  numFrames?: number;
  prompt: string;
  imageBase64: string | null;
}

export const PAGE_SIZE = 20;
export const jobPath = (id: string) => `/api/jobs/${encodeURIComponent(id)}`;
export const isActive = (status: Status) => status !== "COMPLETED" && status !== "FAILED";

export class ApiError extends Error {}

async function request(path: string, options?: RequestInit): Promise<Response> {
  let response: Response;
  try {
    response = await fetch(path, options);
  } catch (error) {
    if (options?.signal?.aborted) throw error;
    throw new ApiError("Could not reach the local API. Check that it is running and try again.");
  }
  if (!response.ok) {
    if (response.status === 413 && path === "/api/chat") {
      throw new ApiError("This chat exceeds the upload limit. Use a smaller attachment or start a new chat.");
    }
    const body: unknown = await response.json().catch(() => null);
    const detail = body && typeof body === "object" && "detail" in body ? body.detail : null;
    throw new ApiError(typeof detail === "string" ? detail : `The local API returned HTTP ${response.status}.`);
  }
  return response;
}

function readJob(value: unknown): Job {
  if (!value || typeof value !== "object") throw new ApiError("The API returned an invalid job.");
  const job = value as Partial<Job>;
  if (
    typeof job.id !== "string" || typeof job.prompt !== "string" ||
    typeof job.seed !== "string" || typeof job.createdAt !== "string" ||
    typeof job.updatedAt !== "string" || !job.status || !statuses.includes(job.status) ||
    (job.completedAt !== null && typeof job.completedAt !== "string") ||
    (job.objectKey !== null && typeof job.objectKey !== "string") ||
    (job.inferenceDurationMs !== null && typeof job.inferenceDurationMs !== "number") ||
    (job.quality != null && !["standard", "draft", "turbo"].includes(job.quality)) ||
    (job.error !== null && typeof job.error !== "string")
  ) throw new ApiError("The API returned an invalid job.");
  return job as Job;
}

export async function listJobs(offset: number, kind: MediaKind, signal?: AbortSignal): Promise<Job[]> {
  const response = await request(`/api/jobs?limit=${PAGE_SIZE}&offset=${offset}&kind=${kind}`, { signal });
  const data: unknown = await response.json();
  if (!Array.isArray(data)) throw new ApiError("The API returned invalid job history.");
  return data.map(readJob);
}

export async function readJobStatus(id: string, signal?: AbortSignal) {
  const response = await request(jobPath(id), { signal });
  const delay = Number(response.headers.get("Retry-After"));
  return { job: readJob(await response.json()), delay: Number.isFinite(delay) && delay > 0 ? delay * 1000 : 3000 };
}

export async function videoConfig(signal: AbortSignal) {
  const response = await request("/api/videos/config", { signal });
  const config: unknown = await response.json();
  if (config && typeof config === "object" && "enabled" in config && typeof config.enabled === "boolean") {
    return { enabled: config.enabled, turbo: "turbo" in config && config.turbo === true };
  }
  throw new ApiError("The API returned an invalid video configuration.");
}

export interface VideoBudget {
  limitCents: number;
  spentCents: number;
  confirmCents: number;
  estimates: Record<VideoQuality, Record<string, number>>;
}

export async function videoBudget(signal: AbortSignal): Promise<VideoBudget> {
  const response = await request("/api/videos/budget", { signal });
  return response.json();
}

export async function saveVideoLimit(cents: number) {
  await request("/api/videos/budget?limitCents=" + cents, { method: "PUT" });
}

export async function submitJob(draft: Draft | VideoDraft, key: string, confirmedCents?: number): Promise<Job> {
  const video = "imageBase64" in draft;
  const response = await request(video ? "/api/videos" : "/api/jobs", {
    method: "POST",
    headers: { "Content-Type": "application/json", "Idempotency-Key": key,
      ...(confirmedCents === undefined ? {} : { "X-Confirmed-Video-Cents": String(confirmedCents) }) },
    body: JSON.stringify(video ? draft : { prompt: draft.prompt, seed: draft.seed || null }),
  });
  return readJob(await response.json());
}

export async function mediaUrl(id: string, kind: MediaKind, download = false, signal?: AbortSignal): Promise<string> {
  const response = await request(`${jobPath(id)}/${kind}-url${download ? "?download=true" : ""}`, { signal });
  const data: unknown = await response.json();
  const signed = data && typeof data === "object"
    ? (kind === "image" && "imageUrl" in data ? data.imageUrl : kind === "video" && "videoUrl" in data ? data.videoUrl : null)
    : null;
  if (typeof signed === "string") {
    let url: URL;
    try {
      url = new URL(signed);
    } catch {
      throw new ApiError("The API returned an invalid media URL.");
    }
    if (url.protocol === "https:" && url.hostname.endsWith(".r2.cloudflarestorage.com")) return url.href;
  }
  throw new ApiError("The API returned an invalid R2 media URL.");
}

export async function deleteJob(id: string): Promise<void> {
  await request(jobPath(id), { method: "DELETE" });
}

export function readAttachment(image: File): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => {
      const encoded = typeof reader.result === "string" ? reader.result.split(",")[1] : undefined;
      if (encoded) resolve(encoded);
      else reject(new ApiError("The selected image is empty."));
    };
    reader.onerror = () => reject(new ApiError("The selected image could not be read."));
    reader.readAsDataURL(image);
  });
}

export interface ChatQuestion {
  prompt: string;
  imageBase64: string | null;
}

export interface ChatExchange extends ChatQuestion {
  answer: string;
}

export async function askChat(question: ChatQuestion, history: ChatExchange[]): Promise<string> {
  const response = await request("/api/chat", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ ...question, history }),
  });
  const submission: unknown = await response.json();
  if (submission && typeof submission === "object" && "id" in submission && typeof submission.id === "string") {
    return submission.id;
  }
  throw new ApiError("The API returned an invalid Chat job.");
}

type ChatStatus =
  | { status: "PENDING" }
  | { status: "COMPLETED"; text: string; truncated: boolean }
  | { status: "FAILED"; error: string };

export async function readChatStatus(ticket: string, signal?: AbortSignal): Promise<ChatStatus> {
  const response = await request(`/api/chat/${encodeURIComponent(ticket)}`, { signal });
  const answer: unknown = await response.json();
  if (answer && typeof answer === "object" && "status" in answer) {
    if (answer.status === "PENDING") return { status: "PENDING" };
    if (answer.status === "COMPLETED" && "text" in answer && typeof answer.text === "string") {
      return {
        status: "COMPLETED",
        text: answer.text,
        truncated: "truncated" in answer && answer.truncated === true,
      };
    }
    if (answer.status === "FAILED" && "error" in answer && typeof answer.error === "string") {
      return { status: "FAILED", error: answer.error };
    }
  }
  throw new ApiError("The API returned an invalid Chat result.");
}
