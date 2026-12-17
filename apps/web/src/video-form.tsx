import { useMutation, useQuery } from "@tanstack/react-query";
import { Clapperboard, ImagePlus } from "lucide-react";
import { useRef, useState, type FormEvent, type Ref } from "react";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { readAttachment, saveVideoLimit, videoBudget, videoConfig, type VideoDraft, type VideoQuality } from "./api";

function dollars(cents: number) {
  return "$" + (cents / 100).toFixed(2);
}

export function VideoForm({ quality, setQuality, promptRef, prompt, setPrompt, numFrames, setNumFrames, submit, pending, error }: {
  quality: VideoQuality;
  setQuality: (quality: VideoQuality) => void;
  numFrames: number;
  setNumFrames: (frames: number) => void;
  promptRef: Ref<HTMLTextAreaElement>;
  prompt: string;
  setPrompt: (prompt: string) => void;
  submit: (draft: VideoDraft, confirmed: number) => void;
  pending: boolean;
  error?: string;
}) {
  const [frame, setFrame] = useState<File | null>(null);
  const [issue, setIssue] = useState("");
  const [reading, setReading] = useState(false);
  const input = useRef<HTMLInputElement>(null);
  const config = useQuery({
    queryKey: ["video-config"], queryFn: ({ signal }) => videoConfig(signal),
  });
  const budget = useQuery({ queryKey: ["video-budget"], queryFn: ({ signal }) => videoBudget(signal) });
  const save = useMutation({ mutationFn: saveVideoLimit, onSuccess: async () => { await budget.refetch(); } });
  const estimate = budget.data?.estimates[quality][numFrames];
  const remaining = budget.data ? Math.max(0, budget.data.limitCents - budget.data.spentCents) : 0;
  const busy = pending || reading || save.isPending || budget.isFetching;

  function editLimit() {
    if (!budget.data) return;
    const input = window.prompt("Total video budget in USD, including previous reservations",
      (budget.data.limitCents / 100).toFixed(2));
    if (input === null) return;
    if (!/^\d{1,4}(\.\d{1,2})?$/.test(input)) {
      window.alert("Enter an amount from 0 to 9999.99.");
      return;
    }
    save.mutate(Math.round(Number(input) * 100));
  }
  const enabled = estimate !== undefined && estimate <= remaining && config.data?.enabled && (quality !== "turbo" || config.data.turbo);

  function chooseFrame(file: File | null) {
    const invalid = file && (!["image/jpeg", "image/png", "image/webp"].includes(file.type)
      || file.size === 0 || file.size > 4 * 1024 * 1024);
    setIssue(invalid ? "Choose a JPEG, PNG, or WebP image up to 4 MiB." : "");
    setFrame(invalid ? null : file);
  }

  async function generate(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!enabled || busy || issue || !prompt.trim()) return;
    if (!budget.data || estimate === undefined) return;
    if (estimate >= budget.data.confirmCents && !window.confirm(
      `Generate for about ${dollars(estimate)}? Estimated video budget left afterward: ${dollars(remaining - estimate)}. Actual charges may vary.`
    )) return;
    setReading(true);
    try {
      submit({ prompt: prompt.trim(), imageBase64: frame ? await readAttachment(frame) : null,
        quality: quality === "standard" ? undefined : quality,
        numFrames: numFrames === 124 ? undefined : numFrames }, estimate);
    } catch {
      setIssue("The starting frame could not be read. Choose the file again.");
    } finally {
      setReading(false);
    }
  }

  return <form className="control-panel" onSubmit={(event) => void generate(event)}>
    <h2 className="control-heading">Create a video</h2>
    <div>
      <Label htmlFor="video-prompt">Scene description</Label>
      <Textarea ref={promptRef} id="video-prompt" value={prompt} maxLength={4000} rows={5} required
        placeholder="Describe the scene, camera movement, and sound…"
        onChange={(event) => setPrompt(event.target.value)} />
    </div>
    <div>
      <Label className="attachment-label" htmlFor="video-frame">
        <ImagePlus size={16} aria-hidden="true" /> Starting frame <span>Optional</span>
      </Label>
      <Input id="video-frame" ref={input} type="file" accept="image/jpeg,image/png,image/webp"
        disabled={busy} aria-invalid={Boolean(issue)} aria-describedby="frame-help"
        onChange={(event) => chooseFrame(event.target.files?.[0] ?? null)} />
      <p className="attachment-help" id="frame-help">Animate a JPEG, PNG, or WebP up to 4 MiB. Leave empty for text to video.</p>
      {frame || issue ? <button className="text-button mt-2" type="button" disabled={busy}
        onClick={() => { if (input.current) input.current.value = ""; chooseFrame(null); }}>Remove frame</button> : null}
      {issue ? <p className="field-error" role="alert">{issue}</p> : null}
    </div>
    <div className="model-settings">
      <h3>Clip settings</h3>
      <dl><div><dt><label htmlFor="video-quality">Quality</label></dt><dd>
        <select id="video-quality" value={quality} onChange={(event) => {
          const value = event.target.value;
          if (value === "standard" || value === "draft" || value === "turbo") setQuality(value);
        }}>
          <option value="standard">Standard · 49 steps</option>
          <option value="draft">Draft · 20 steps</option>
          <option value="turbo" disabled={!config.data?.turbo}>Turbo · 8 steps</option>
        </select>
      </dd></div><div><dt><label htmlFor="video-duration">Duration</label></dt><dd>
        <select id="video-duration" value={numFrames} onChange={(event) => setNumFrames(Number(event.target.value))}>
          {[124, 192, 243, 294, 345].map((frames) => <option key={frames} value={frames}>
            {Number((frames / 24).toFixed(1))} seconds
          </option>)}
        </select>
      </dd></div>
        <div><dt>Frame rate</dt><dd>24 fps</dd></div><div><dt>Format</dt><dd>MP4 · Stereo</dd></div></dl>
    </div>
    <div className="generate-action">
      {budget.data && estimate !== undefined ? <div aria-live="polite">
        <strong>Estimated cost {dollars(estimate)}</strong>
        <p>{dollars(remaining)} of {dollars(budget.data.limitCents)} left ·{" "}
          <button type="button" className="text-button" disabled={busy} onClick={editLimit}>Edit limit</button>
        </p>
        <p className="attachment-help">Video estimates only. Modal charges may vary.</p>
        {estimate > remaining ? <p className="field-error">This estimate exceeds your video budget.</p> : null}
      </div> : null}
      {budget.isError ? <button type="button" onClick={() => void budget.refetch()}>Reload video budget</button> : null}
      {save.error ? <p role="alert">{save.error.message}</p> : null}
      <Button type="submit" variant="primary" disabled={!enabled || busy || Boolean(issue) || !prompt.trim()}>
        <Clapperboard size={17} aria-hidden="true" /> {pending || reading ? "Submitting…" : "Generate video"}
      </Button>
      {config.data?.enabled === false ? <p className="attachment-help" role="status">
        Video generation is disabled. After deploying MiniMax-H3, set <code>QWEN_API_ENABLE_VIDEO=1</code> and restart Studio.
      </p> : null}
      {config.isError ? <div className="field-error" role="alert">{config.error.message}
        <Button type="button" variant="ghost" onClick={() => void config.refetch()}>Retry</Button></div> : null}
      {error ? <p className="field-error" role="alert">{error}</p> : null}
    </div>
  </form>;
}
