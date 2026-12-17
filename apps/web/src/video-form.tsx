import { useQuery } from "@tanstack/react-query";
import { Clapperboard, ImagePlus } from "lucide-react";
import { useRef, useState, type FormEvent, type Ref } from "react";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { validSeed } from "./submission";
import { resolutions, type VideoResolution, readAttachment, videoConfig, type VideoDraft, type VideoQuality } from "./api";

export function VideoForm({ resolution, setResolution, seed, setSeed, quality, setQuality, promptRef, prompt, setPrompt, numFrames, setNumFrames, submit, pending, error }: {
  resolution: VideoResolution;
  setResolution: (resolution: VideoResolution) => void;
  seed: string;
  setSeed: (seed: string) => void;
  quality: VideoQuality;
  setQuality: (quality: VideoQuality) => void;
  numFrames: number;
  setNumFrames: (frames: number) => void;
  promptRef: Ref<HTMLTextAreaElement>;
  prompt: string;
  setPrompt: (prompt: string) => void;
  submit: (draft: VideoDraft) => void;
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
  const busy = pending || reading;
  const enabled = config.data?.enabled && validSeed(seed) &&
    (resolution === "auto" || config.data.resolution) && (quality !== "turbo" || config.data.turbo);

  function chooseFrame(file: File | null) {
    const invalid = file && (!["image/jpeg", "image/png", "image/webp"].includes(file.type)
      || file.size === 0 || file.size > 4 * 1024 * 1024);
    setIssue(invalid ? "Choose a JPEG, PNG, or WebP image up to 4 MiB." : "");
    setFrame(invalid ? null : file);
  }

  async function generate(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!enabled || busy || issue || !prompt.trim()) return;
    setReading(true);
    try {
      submit({ prompt: prompt.trim(), imageBase64: frame ? await readAttachment(frame) : null,
        resolution: resolution === "auto" ? undefined : resolution, seed: seed || undefined,
        quality: quality === "standard" ? undefined : quality,
        numFrames: numFrames === 124 ? undefined : numFrames });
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
      </dd></div><div><dt><label htmlFor="video-resolution">Resolution</label></dt><dd>
        <select id="video-resolution" value={resolution} disabled={!config.data?.resolution} onChange={(event) => {
          const size = resolutions.find((option) => option === event.target.value);
          if (size) setResolution(size);
        }}>
          {resolutions.map((size) => <option key={size} value={size}>
            {size === "auto" ? "Automatic" : size === "native" ? "Native · 768p" : size}
          </option>)}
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
    <div>
      <Label htmlFor="video-seed">Seed (optional)</Label>
      <Input id="video-seed" inputMode="numeric" value={seed} onChange={(event) => setSeed(event.target.value)} />
      {!validSeed(seed) ? <p className="field-error">Use a whole number from 0 to 9223372036854775807.</p> : null}
      {config.data && !config.data.resolution ? <p className="attachment-help">Custom sizes require the updated video worker.</p> : null}
    </div>
    <div className="generate-action">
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
