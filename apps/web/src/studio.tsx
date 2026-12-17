import { queryOptions, useInfiniteQuery, useMutation, useQueries, useQuery, useQueryClient } from "@tanstack/react-query";
import {
  ArrowDownToLine, Clock3, Film, ImageIcon, LoaderCircle, MessageSquareText, RotateCcw, Trash2,
} from "lucide-react";
import { useEffect, useRef, useState, type FormEvent } from "react";

import {
  deleteJob, mediaUrl, isActive, listJobs, PAGE_SIZE, readJobStatus, submitJob,
  type Draft, type Job, type Status, type MediaKind, type VideoDraft, type VideoQuality, type VideoResolution,
} from "./api";
import { submissionTicket, validSeed } from "./submission";
import { VideoForm } from "./video-form";
import { Chat } from "./chat";
import {
  AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent, AlertDialogDescription,
  AlertDialogFooter, AlertDialogTitle, AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";

const samplePrompt = "A blue ceramic mug on a wooden table in soft morning light.";
const statusNames: Record<Status, string> = {
  SUBMITTING: "Submitting", PENDING: "Pending", UNKNOWN: "Unconfirmed",
  COMPLETED: "Completed", FAILED: "Failed",
};
const dateFormat = new Intl.DateTimeFormat(undefined, { dateStyle: "medium", timeStyle: "short" });

function StatusBadge({ status }: { status: Status }) {
  return <Badge className={`status status-${status.toLowerCase()}`}><i />{statusNames[status]}</Badge>;
}

function Elapsed({ job }: { job: Job }) {
  const active = isActive(job.status);
  const [time, setTime] = useState(Date.now);
  useEffect(() => {
    if (!active) return;
    const timer = window.setInterval(() => setTime(Date.now()), 1000);
    return () => window.clearInterval(timer);
  }, [active]);
  if (!active && job.inferenceDurationMs === null) return null;
  const seconds = Math.max(0, Math.floor(
    active ? (time - Date.parse(job.createdAt)) / 1000 : (job.inferenceDurationMs ?? 0) / 1000,
  ));
  const label = `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`;
  return <span className="elapsed"><Clock3 size={14} />{label} {active ? "elapsed" : "inference"}</span>;
}

function OutputMedia({ job, kind, thumbnail = false }: { job: Job; kind: MediaKind; thumbnail?: boolean }) {
  const triedRefresh = useRef(false);
  const [loadFailed, setLoadFailed] = useState(false);
  const link = useQuery({
    queryKey: [kind, job.id],
    queryFn: ({ signal }) => mediaUrl(job.id, kind, false, signal),
    staleTime: 240_000,
  });
  function refresh() {
    setLoadFailed(false);
    triedRefresh.current = true;
    void link.refetch();
  }
  if (link.isError || loadFailed) {
    return thumbnail
      ? <ImageIcon aria-label={`${kind} unavailable`} />
      : <div className="preview-message"><ImageIcon /><p>{kind === "video" ? "Video" : "Image"} preview unavailable.</p>
        <Button onClick={refresh}>Reload {kind}</Button></div>;
  }
  if (!link.data || link.isFetching) {
    return <div className="preview-message"><LoaderCircle className="spinner" aria-label={`Loading ${kind}`} /></div>;
  }
  function handleError() {
    if (triedRefresh.current) setLoadFailed(true);
    else refresh();
  }
  if (kind === "video") return <video src={link.data} controls={!thumbnail} playsInline
    muted={thumbnail} preload="metadata" aria-label={job.prompt} onError={handleError} />;
  return <img
    src={link.data}
    alt={thumbnail ? "" : job.prompt}
    loading={thumbnail ? "lazy" : "eager"}
    referrerPolicy="no-referrer"
    onError={handleError}
  />;
}

function Preview({ job, kind, onReuse, onDelete }: {
  kind: MediaKind;
  job: Job | undefined;
  onReuse: (job: Job) => void;
  onDelete: (id: string) => Promise<void>;
}) {
  const download = useMutation({
    mutationFn: async (id: string) => {
      const url = await mediaUrl(id, kind, true);
      const anchor = document.createElement("a");
      anchor.href = url;
      anchor.referrerPolicy = "no-referrer";
      anchor.click();
    },
  });
  const [confirm, setConfirm] = useState(false);
  const remove = useMutation({ mutationFn: onDelete, onSuccess: () => setConfirm(false) });
  return (
    <section className="preview-panel" aria-labelledby={`${kind}-preview`}>
      <div className="preview-heading">
        <h2 id={`${kind}-preview`}>Preview</h2>
        <div aria-live="polite">
          {job ? <StatusBadge status={job.status} /> : kind === "image" ? <Badge className="sample-badge">Sample output</Badge> : null}
        </div>
      </div>
      <div className="stage">
        <div className={kind === "video" ? "video-frame" : "preview-frame"}>
          {!job && kind === "video" ? (
            <div className="video-empty"><Film size={38} strokeWidth={1.2} aria-hidden="true" />
              <p>Your generated video will appear here.</p></div>
          ) : !job ? (
            <img src="/baseline-sample.png" alt="A blue ceramic mug on a wooden table in soft morning light" />
          ) : job.status === "COMPLETED" ? (
            <OutputMedia key={job.id} job={job} kind={kind} />
          ) : (
            <div className="preview-message" role="status">
              {job.status === "PENDING" || job.status === "SUBMITTING"
                ? <LoaderCircle className="spinner" size={32} />
                : <ImageIcon size={30} />}
              <strong>{statusNames[job.status]}</strong>
              <p>{job.error ?? `Your ${kind} will appear here when the job finishes.`}</p>
              {job.status === "UNKNOWN" ? <p>Keep this job open while the API checks its outcome.</p> : null}
            </div>
          )}
        </div>
      </div>
      {job || kind === "image" ? <div className="preview-footer">
        <div className="preview-caption">
          <p title={job?.prompt ?? samplePrompt}>{job?.prompt ?? samplePrompt}</p>
          <div className="caption-meta">
            {kind === "image" ? <><span>768 × 1152</span><span>PNG</span></> : <><span>24 fps</span><span>MP4</span></>}
            {job ? <><span>Seed {job.seed}</span><Elapsed job={job} /></> : null}
          </div>
        </div>
        {job ? (
          <div className="preview-actions">
            {job.status === "COMPLETED" ? (
              <Button onClick={() => download.mutate(job.id)} disabled={download.isPending}>
                <ArrowDownToLine size={16} />{download.isPending ? "Preparing…" : "Download"}
              </Button>
            ) : null}
            {!isActive(job.status) ? (
              <>
                <Button variant="ghost" onClick={() => onReuse(job)}>
                  <RotateCcw size={15} />{kind === "video" ? "Reuse prompt" : job.status === "FAILED" ? "Retry settings" : "Reuse settings"}
                </Button>
                <AlertDialog open={confirm} onOpenChange={(open) => {
                  if (!remove.isPending) {
                    setConfirm(open);
                    if (open) remove.reset();
                  }
                }}>
                  <AlertDialogTrigger asChild>
                    <Button variant="ghost" className="delete-button" aria-label="Delete job">
                      <Trash2 size={16} />
                    </Button>
                  </AlertDialogTrigger>
                  <AlertDialogContent>
                    <AlertDialogTitle>Delete job?</AlertDialogTitle>
                    <AlertDialogDescription>
                      {job.status === "COMPLETED"
                        ? `This permanently deletes the stored ${kind} and removes the job from history.`
                        : "This removes the job from history."}
                    </AlertDialogDescription>
                    {remove.error ? <p className="field-error" role="alert">{remove.error.message}</p> : null}
                    <AlertDialogFooter>
                      <AlertDialogCancel asChild>
                        <Button disabled={remove.isPending}>Keep job</Button>
                      </AlertDialogCancel>
                      <AlertDialogAction asChild>
                        <Button variant="destructive" disabled={remove.isPending} onClick={(event) => {
                          event.preventDefault();
                          remove.mutate(job.id);
                        }}>
                          {remove.isPending ? "Deleting…" : "Delete job"}
                        </Button>
                      </AlertDialogAction>
                    </AlertDialogFooter>
                  </AlertDialogContent>
                </AlertDialog>
              </>
            ) : null}
          </div>
        ) : null}
      </div> : null}
      {download.error ? <p className="inline-error" role="alert">{download.error.message}</p> : null}
    </section>
  );
}

function GenerationWorkspace({ kind, hidden }: { kind: MediaKind; hidden: boolean }) {
  const historyKey = ["jobs", kind] as const;
  const video = kind === "video";
  const [draft, setDraft] = useState<Draft>({ prompt: "", seed: "" });
  const [resolution, setResolution] = useState<VideoResolution>("auto");
  const [quality, setQuality] = useState<VideoQuality>("standard");
  const [numFrames, setNumFrames] = useState(124);
  const [selection, select] = useState<string | null>(null);
  const [gallery, setGallery] = useState(false);
  const promptRef = useRef<HTMLTextAreaElement>(null);
  const queryClient = useQueryClient();
  const history = useInfiniteQuery({
    queryKey: historyKey,
    initialPageParam: 0,
    enabled: !hidden,
    queryFn: ({ pageParam, signal }) => listJobs(pageParam, kind, signal),
    getNextPageParam: (lastPage, _, offset) => lastPage.length === PAGE_SIZE ? offset + PAGE_SIZE : undefined,
  });
  const submitted = useMutation({
    mutationFn: async (input: Draft | VideoDraft) => {
      const ticket = await submissionTicket(input);
      const result = await submitJob(input, ticket.id);
      ticket.acknowledge();
      return result;
    },
    onSuccess: (job) => {
      select(job.id);
      queryClient.setQueryData(historyKey, (data: typeof history.data) => data
        ? { ...data, pages: [[job, ...(data.pages[0] ?? []).filter((item) => item.id !== job.id)], ...data.pages.slice(1)] }
        : { pages: [[job]], pageParams: [0] });
      void queryClient.invalidateQueries({ queryKey: historyKey });
    },
  });
  const savedJobs = [...new Map(history.data?.pages.flat().map((job) => [job.id, job])).values()];
  const activeJobs = savedJobs.filter((job) => isActive(job.status));
  const polled = useQueries({ queries: activeJobs.map((job) => queryOptions({
    queryKey: ["job", job.id],
    queryFn: ({ signal }) => readJobStatus(job.id, signal),
    staleTime: 0,
    refetchInterval: (query) => {
      const current = query.state.data;
      if (!isActive(current?.job.status ?? job.status)) return false;
      if (query.state.status === "error") return 20_000;
      return current?.delay ?? (job.status === "UNKNOWN" ? 20_000 : 3000);
    },
  })) });
  const refreshed = new Map(polled.flatMap(({ data }) => data ? [[data.job.id, data.job]] : []));
  const jobs = savedJobs.map((job) => refreshed.get(job.id) ?? job);
  const selectedJob = jobs.find((job) => job.id === selection) ?? jobs[0];
  const visibleJobs = gallery ? jobs.filter((job) => job.status === "COMPLETED") : jobs;
  const seedIsValid = validSeed(draft.seed);

  function generate(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const prompt = draft.prompt.trim();
    if (!prompt || !seedIsValid || submitted.isPending) return;
    submitted.mutate({ prompt, seed: draft.seed ? BigInt(draft.seed).toString() : "" });
  }

  function reuse(job: Job) {
    if (video) {
      setNumFrames(job.numFrames ?? 124);
      setResolution(job.resolution ?? "auto");
      setQuality(job.quality ?? "standard");
    }
    setDraft({ prompt: job.prompt, seed: job.seed });
    promptRef.current?.focus();
  }

  async function remove(id: string) {
    await deleteJob(id);
    queryClient.removeQueries({ queryKey: [kind, id] });
    await queryClient.invalidateQueries({ queryKey: historyKey });
  }

  return (
      <div id={video ? "video-workspace" : "create-workspace"} hidden={hidden}>
        <div className="workspace">
          {video ? <VideoForm resolution={resolution} setResolution={setResolution}
            seed={draft.seed} setSeed={(seed) => setDraft({ ...draft, seed })}
            quality={quality} setQuality={setQuality} numFrames={numFrames} setNumFrames={setNumFrames} promptRef={promptRef} prompt={draft.prompt} setPrompt={(prompt) => setDraft({ ...draft, prompt })}
            submit={(input) => submitted.mutate(input)} pending={submitted.isPending} error={submitted.error?.message} />
            : <form className="control-panel" onSubmit={generate}>
            <h2 className="control-heading">Create an image</h2>
            <div className="prompt-field">
              <Label htmlFor="prompt">Prompt</Label>
              <Textarea id="prompt" ref={promptRef} value={draft.prompt}
                maxLength={4000} rows={5} required placeholder="Describe the image you want to create…"
                onChange={(event) => setDraft({ ...draft, prompt: event.target.value })} />
              <div className="prompt-footer">
                <button type="button" className="text-button"
                  onClick={() => { setDraft({ ...draft, prompt: samplePrompt }); promptRef.current?.focus(); }}>
                  Use sample prompt
                </button>
                <span>{draft.prompt.length} / 4000</span>
              </div>
            </div>
            <div className="model-settings">
              <h3>Model settings</h3>
              <dl>
                <div><dt>Resolution</dt><dd>768 × 1152</dd></div>
                <div><dt>Steps</dt><dd>35</dd></div>
                <div><dt>Guidance</dt><dd>5.0</dd></div>
              </dl>
              <Label htmlFor="seed">Seed <span>Optional</span></Label>
              <Input id="seed" inputMode="numeric" type="text" autoComplete="off" maxLength={19}
                value={draft.seed} placeholder="Random"
                aria-invalid={!seedIsValid} aria-describedby={!seedIsValid ? "seed-error" : undefined}
                onChange={(event) => setDraft({ ...draft, seed: event.target.value })} />
              {!seedIsValid ? <p id="seed-error" className="field-error">Enter a whole number from 0 to 2⁶³ − 1.</p> : null}
            </div>
            <div className="generate-action">
              <Button variant="primary" type="submit"
                disabled={!draft.prompt.trim() || !seedIsValid || submitted.isPending}>
                {submitted.isPending ? <LoaderCircle aria-hidden="true" className="spinner" size={18} /> : null}
                {submitted.isPending ? "Submitting…" : "Generate image"}
              </Button>
              {submitted.error ? <p className="field-error" role="alert">{submitted.error.message}</p> : null}
            </div>
          </form>}
          {!hidden ? <Preview kind={kind} key={selectedJob?.id ?? "sample"} job={selectedJob} onReuse={reuse} onDelete={remove} /> : null}
        </div>
        <section className="library" aria-labelledby={`${kind}-history`}>
          <div className="library-heading">
            <h2 id={`${kind}-history`}>{video ? "Video history" : "Job history"}</h2>
            <div className="view-toggle" aria-label="History view" role="group">
              <Button variant="ghost" aria-pressed={!gallery} onClick={() => setGallery(false)}>All jobs</Button>
              <Button variant="ghost" aria-pressed={gallery} onClick={() => setGallery(true)}>Gallery</Button>
            </div>
          </div>
          {history.isPending ? <p className="library-message" role="status">Loading job history…</p> : null}
          {history.isError ? <div className="library-message" role="alert">
            <span>{history.error.message}</span><Button onClick={() => void history.refetch()}>Retry</Button>
          </div> : null}
          {polled.some((query) => query.isError) ? <p className="library-message" role="status">A job status could not be refreshed. The studio will retry.</p> : null}
          {!history.isPending && !history.isError && visibleJobs.length === 0
            ? <p className="library-message">{gallery ? `No completed ${kind}s on the loaded pages.` : `Your generated ${kind}s and pending jobs will appear here.`}</p> : null}
          <ul className={gallery ? "gallery-grid" : "job-list"}>
            {visibleJobs.map((job) => (
              <li key={job.id}>
                <button className="job-row" aria-pressed={selectedJob?.id === job.id} onClick={() => {
                  select(job.id);
                  document.getElementById(`${kind}-preview`)?.scrollIntoView?.({ block: "nearest" });
                }}>
                  {gallery ? <div className={video ? "video-thumbnail" : "thumbnail"}><OutputMedia job={job} kind={kind} thumbnail /></div> : null}
                  <span className="job-description">
                    <strong>{job.prompt}</strong><span>{dateFormat.format(new Date(job.createdAt))}</span>
                  </span>
                  {!gallery ? <StatusBadge status={job.status} /> : null}
                </button>
              </li>
            ))}
          </ul>
          {history.hasNextPage ? <Button className="load-more" disabled={history.isFetchingNextPage}
            onClick={() => void history.fetchNextPage()}>{history.isFetchingNextPage ? "Loading…" : "Load older jobs"}</Button> : null}
        </section>
      </div>
  );
}

export function App() {
  const [workspace, setWorkspace] = useState<"chat" | "video" | "create">("chat");
  const creating = workspace === "create";
  return (
    <main className="shell">
      <header className="studio-heading">
        <h1><img src="/studio-icon.png" alt="" width={48} height={48} />Studio</h1>
      </header>
      <div className="workspace-toolbar">
        <nav className="workspace-nav" aria-label="Workspace">
          <Button variant="ghost" aria-controls="chat-workspace" aria-pressed={workspace === "chat"}
            onClick={() => setWorkspace("chat")}><MessageSquareText aria-hidden="true" size={16} />Chat</Button>
          <Button variant="ghost" aria-controls="create-workspace" aria-pressed={creating}
            onClick={() => setWorkspace("create")}><ImageIcon aria-hidden="true" size={16} />Image</Button>
          <Button variant="ghost" aria-controls="video-workspace" aria-pressed={workspace === "video"}
            onClick={() => setWorkspace("video")}><Film aria-hidden="true" size={16} />Video</Button>
        </nav>
        <p className="active-model" aria-live="polite"><span>Model</span> {workspace === "video" ? "MiniMax H3" : creating ? "Qwen Image 2.1" : "Qwen4-35B-A3B"}</p>
      </div>
      <GenerationWorkspace kind="video" hidden={workspace !== "video"} />
      <GenerationWorkspace kind="image" hidden={!creating} />
      <Chat hidden={workspace !== "chat"} />
    </main>
  );
}
