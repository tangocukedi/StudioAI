// @vitest-environment jsdom
import { webcrypto } from "node:crypto";

import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";

import type { Job } from "./api";
import { App } from "./studio";

const job: Job = {
  id: "a-test-job",
  prompt: "A mug next to a window",
  seed: "9223372036854775807",
  status: "COMPLETED",
  createdAt: "2026-11-29T12:00:00Z",
  updatedAt: "2026-11-29T12:02:00Z",
  completedAt: "2026-11-29T12:02:00Z",
  objectKey: "images/a-test-job.png",
  inferenceDurationMs: 120_000,
  error: null,
};
const link = "https://example.r2.cloudflarestorage.com/bucket/image.png?X-Amz-Signature=fixture";

function mount(mock: (path: string, init?: RequestInit) => Response) {
  const fetchMock = vi.fn(async (path: string, init?: RequestInit) => path === "/api/videos/config" ? Response.json({ enabled: true })
    : path === "/api/videos/budget" ? Response.json({ limitCents: 1200, spentCents: 0, confirmCents: 150,
      estimates: { standard: { 124: 250, 345: 696 }, draft: { 345: 418 }, turbo: {} } }) : mock(path, init));
  vi.stubGlobal("fetch", fetchMock);
  vi.stubGlobal("crypto", webcrypto);
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: Infinity } } });
  render(<QueryClientProvider client={client}><App /></QueryClientProvider>);
  return fetchMock;
}

afterEach(() => {
  cleanup();
  sessionStorage.clear();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

describe("generation studio", () => {
  it.each([false, true])("switches to Video and generates a playable MP4 (starting frame: %s)", async (withFrame) => {
    const confirm = vi.spyOn(window, "confirm").mockReturnValueOnce(false).mockReturnValue(true);
    let queued = false;
    const pending = { ...job, status: "PENDING", objectKey: null };
    const fetchMock = mount((path, init) => {
      if (path.startsWith("/api/jobs?")) return Response.json(queued ? [pending] : []);
      if (path === "/api/videos" && init?.method === "POST") {
        queued = true;
        return Response.json(pending, { status: 202 });
      }
      if (path.endsWith("/video-url")) return Response.json({ videoUrl: link });
      if (path === "/api/jobs/a-test-job") return Response.json({ ...job, objectKey: "videos/a-test-job.mp4" });
      return new Response(null, { status: 404 });
    });
    fireEvent.click(screen.getByRole("button", { name: "Video" }));
    expect(screen.queryByRole("heading", { name: "Create an image" })).toBeNull();
    fireEvent.change(screen.getByLabelText("Scene description"), { target: { value: job.prompt } });
    if (withFrame) fireEvent.change(screen.getByLabelText(/Starting frame/), {
      target: { files: [new File(["fixture"], "frame.png", { type: "image/png" })] },
    });
    await waitFor(() => expect(screen.getByRole("button", { name: "Generate video" })).toHaveProperty("disabled", false));
    expect(screen.getByRole("option", { name: /Turbo/ })).toHaveProperty("disabled", true);
    if (withFrame) {
      fireEvent.change(screen.getByLabelText("Duration"), { target: { value: "345" } });
      fireEvent.change(screen.getByLabelText("Quality"), { target: { value: "draft" } });
    }
    fireEvent.click(screen.getByRole("button", { name: "Generate video" }));
    expect(confirm).toHaveBeenCalledOnce();
    expect(queued).toBe(false);
    fireEvent.click(screen.getByRole("button", { name: "Generate video" }));
    const player = await screen.findByLabelText(job.prompt);
    expect(player.tagName).toBe("VIDEO");
    expect(player.getAttribute("src")).toBe(link);
    expect(player.hasAttribute("controls")).toBe(true);
    const post = fetchMock.mock.calls.find(([path]) => path === "/api/videos")?.[1];
    expect(JSON.parse(String(post?.body))).toEqual({ prompt: job.prompt, imageBase64: withFrame ? "Zml4dHVyZQ==" : null, ...(withFrame ? { numFrames: 345, quality: "draft" } : {}) });
    expect(new Headers(post?.headers).get("X-Confirmed-Video-Cents")).toBe(withFrame ? "418" : "250");
    expect(new Headers(post?.headers).get("Idempotency-Key")).toBeTruthy();
  });

  it.each([false, true])("asks Chat and reports a cutoff when truncated is %s", async (truncated) => {
    const fetchMock = mount((path) => {
      if (path.startsWith("/api/jobs?")) return Response.json([]);
      if (path === "/api/chat") return Response.json({ id: "test-ticket" }, { status: 202 });
      if (path === "/api/chat/test-ticket") return Response.json({ status: "COMPLETED", text: "A blue mug.", truncated });
      return new Response(null, { status: 404 });
    });
    const modes = within(screen.getByRole("navigation", { name: "Workspace" }));
    expect(modes.getAllByRole("button").map((button) => button.textContent)).toEqual(["Chat", "Image", "Video"]);
    expect(modes.getByRole("button", { name: "Chat" }).getAttribute("aria-pressed")).toBe("true");
    expect(screen.getByText(/Qwen4-35B-A3B/)).toBeTruthy();
    const workspace = within(screen.getByRole("main"));
    fireEvent.change(workspace.getByRole("textbox", { name: "Question" }), {
      target: { value: "What is in the image?" },
    });
    const file = new File(["fixture"], "mug.png", { type: "image/png" });
    fireEvent.change(workspace.getByLabelText("Image Optional"), { target: { files: [file] } });
    fireEvent.click(workspace.getByRole("button", { name: "Send question" }));
    await workspace.findByText("A blue mug.");
    const notice = workspace.queryByText("Qwen reached its output limit. This answer is incomplete.");
    if (truncated) expect(notice).not.toBeNull();
    else expect(notice).toBeNull();
    const request = fetchMock.mock.calls.find(([path]) => path === "/api/chat")?.[1];
    expect(JSON.parse(String(request?.body))).toEqual({
      prompt: "What is in the image?", imageBase64: "Zml4dHVyZQ==", history: [],
    });
    fireEvent.click(modes.getByRole("button", { name: "Image" }));
    expect(workspace.queryByRole("heading", { name: "Conversation" })).toBeNull();
    fireEvent.click(modes.getByRole("button", { name: "Chat" }));
    expect(workspace.getByText("A blue mug.")).toBeTruthy();
  });

  it("sends long questions and completed exchanges, keeps failed drafts, and starts fresh", async () => {
    let count = 0;
    const fetchMock = mount((path) => {
      if (path.startsWith("/api/jobs?")) return Response.json([]);
      if (path === "/api/chat") return Response.json({ id: String(++count) }, { status: 202 });
      if (path === "/api/chat/2") return Response.json({ status: "FAILED", error: "Too long" });
      return Response.json({ status: "COMPLETED", text: `Reply ${count}`, truncated: false });
    });
    const question = () => screen.getByRole("textbox", { name: "Question" });
    const send = () => fireEvent.click(screen.getByRole("button", { name: "Send question" }));
    const change = (value: string) => fireEvent.change(question(), { target: { value } });
    const bodies = () => fetchMock.mock.calls.filter(([path]) => path === "/api/chat")
      .map(([, init]) => JSON.parse(String(init?.body)));
    const long = "detail ".repeat(700).trim();
    expect(question().hasAttribute("maxlength")).toBe(false);
    change(long);
    fireEvent.change(screen.getByLabelText("Image Optional"), { target: {
      files: [new File(["fixture"], "scene.png", { type: "image/png" })],
    } });
    send();
    await screen.findByText("Reply 1");
    expect(question()).toHaveProperty("value", "");
    change("Follow up");
    send();
    await screen.findByText("Too long");
    expect(question()).toHaveProperty("value", "Follow up");
    expect(screen.getByText("Reply 1")).toBeTruthy();
    change("Try again");
    send();
    await screen.findByText("Reply 3");
    const first = { prompt: long, imageBase64: "Zml4dHVyZQ==", answer: "Reply 1" };
    expect(bodies()[1]).toEqual({ prompt: "Follow up", imageBase64: null, history: [first] });
    expect(bodies()[2]).toEqual({ prompt: "Try again", imageBase64: null, history: [first] });
    change("And then?");
    send();
    await screen.findByText("Reply 4");
    expect(bodies()[3].history).toEqual([first, { prompt: "Try again", imageBase64: null, answer: "Reply 3" }]);
    fireEvent.click(screen.getByRole("button", { name: "New chat" }));
    expect(screen.queryByText("Reply 1")).toBeNull();
    change("New topic");
    send();
    await screen.findByText("Reply 5");
    expect(bodies()[4].history).toEqual([]);
  });

  it("queues one job and switches from polling to a signed preview", async () => {
    const pending: Job = { ...job, status: "PENDING", objectKey: null, completedAt: null, inferenceDurationMs: null };
    let submitted = false;
    const fetchMock = mount((path, init) => {
      if (path.startsWith("/api/jobs?")) return Response.json(submitted ? [pending] : []);
      if (path === "/api/jobs" && init?.method === "POST") {
        submitted = true;
        return Response.json(pending, { status: 202 });
      }
      if (path === "/api/jobs/a-test-job") return Response.json(job);
      if (path.endsWith("/image-url")) return Response.json({ imageUrl: link });
      return new Response(null, { status: 404 });
    });
    fireEvent.click(screen.getByRole("button", { name: "Image" }));
    fireEvent.change(screen.getByLabelText("Prompt"), { target: { value: job.prompt } });
    fireEvent.change(screen.getByLabelText("Seed", { exact: false }), { target: { value: job.seed } });
    fireEvent.click(screen.getByRole("button", { name: "Generate image" }));
    const preview = await screen.findByRole("img", { name: job.prompt });
    expect(preview.getAttribute("src")).toBe(link);
    const post = fetchMock.mock.calls.find(([, input]) => input?.method === "POST")?.[1];
    expect(post?.body).toBe(JSON.stringify({ prompt: job.prompt, seed: job.seed }));
    expect(new Headers(post?.headers).get("Idempotency-Key")).toMatch(/^[a-f0-9-]{36}$/);
    expect(fetchMock.mock.calls.some(([path]) => path === "/api/jobs/a-test-job")).toBe(true);
  });

  it("reuses a confirmed job's settings and confirms deletion before sending it", async () => {
    let deleted = false;
    const fetchMock = mount((path, init) => {
      if (path.startsWith("/api/jobs?")) return Response.json(deleted ? [] : [job]);
      if (path.endsWith("/image-url")) return Response.json({ imageUrl: link });
      if (init?.method === "DELETE") {
        deleted = true;
        return new Response(null, { status: 204 });
      }
      return new Response(null, { status: 404 });
    });
    fireEvent.click(screen.getByRole("button", { name: "Image" }));
    fireEvent.click(await screen.findByRole("button", { name: "Reuse settings" }));
    expect(screen.getByLabelText("Prompt")).toHaveProperty("value", job.prompt);
    expect(screen.getByLabelText("Seed", { exact: false })).toHaveProperty("value", job.seed);
    fireEvent.click(screen.getByRole("button", { name: "Delete job" }));
    const dialog = screen.getByRole("alertdialog", { name: "Delete job?" });
    const cancel = within(dialog).getByRole("button", { name: "Keep job" });
    await waitFor(() => expect(document.activeElement).toBe(cancel));
    fireEvent.keyDown(cancel, { key: "Escape" });
    await waitFor(() => expect(screen.queryByRole("alertdialog")).toBeNull());
    expect(fetchMock.mock.calls.some(([, request]) => request?.method === "DELETE")).toBe(false);
    fireEvent.click(screen.getByRole("button", { name: "Delete job" }));
    fireEvent.click(within(screen.getByRole("alertdialog", { name: "Delete job?" })).getByRole("button", { name: "Delete job" }));
    await waitFor(() => expect(deleted).toBe(true));
    await screen.findByText("Your generated images and pending jobs will appear here.");
  });

  it("retains the same idempotency key when a submission has a transport failure", async () => {
    const keys: Array<string | null> = [];
    mount((path, init) => {
      if (path.startsWith("/api/jobs?")) return Response.json([]);
      if (init?.method === "POST") {
        keys.push(new Headers(init.headers).get("Idempotency-Key"));
        if (keys.length === 1) throw new TypeError("network unavailable");
        return Response.json({ ...job, status: "UNKNOWN" }, { status: 202 });
      }
      return Response.json({ ...job, status: "UNKNOWN" });
    });
    fireEvent.click(screen.getByRole("button", { name: "Image" }));
    fireEvent.change(screen.getByLabelText("Prompt"), { target: { value: job.prompt } });
    fireEvent.click(screen.getByRole("button", { name: "Generate image" }));
    await screen.findByRole("alert");
    fireEvent.click(screen.getByRole("button", { name: "Generate image" }));
    await waitFor(() => expect(keys).toHaveLength(2));
    expect(keys[0]).toBeTruthy();
    expect(keys[1]).toBe(keys[0]);
  });
});
