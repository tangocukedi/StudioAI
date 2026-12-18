import AVKit
import CryptoKit
import SwiftUI

@MainActor
final class MediaLibrary: ObservableObject {
    @Published var prompt = ""
    @Published var seed = ""
    @Published var numFrames = 124
    @Published var resolution = "auto"
    @Published var resolutionEnabled = false
    @Published private(set) var saving = false
    @Published var quality = "standard"
    @Published var turboEnabled = false
    @Published var swap = false
    @Published var sourceVideo: Attachment?
    @Published var character: Attachment?
    @Published var strength = 1.0
    @Published var frame: Attachment?
    @Published var selected: UUID?
    @Published var gallery = false
    @Published var error: String?
    @Published var videoEnabled = false
    @Published private(set) var jobs: [Job] = []
    @Published private(set) var more = true
    @Published private(set) var loading = false
    @Published private(set) var submitting = false
    private var deleted = Set<UUID>()

    func load(_ kind: Workspace, _ api: StudioAPI, next: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await api.history(kind, offset: next ? jobs.count : 0)
            try Task.checkCancellation()
            for job in page where !deleted.contains(job.id) {
                // A status poll may have advanced a job while the page was loading.
                if let old = jobs.first(where: { $0.id == job.id }), old.status != job.status && !old.status.active { continue }
                update(job)
            }
            if next || jobs.count <= 20 { more = page.count == 20 }
            if selected == nil { selected = jobs.first?.id }
            if kind == .video {
                let config = try await api.videoConfig()
                videoEnabled = config.enabled
                turboEnabled = config.turbo == true
                resolutionEnabled = config.resolution == true
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    func update(_ job: Job) {
        guard !deleted.contains(job.id) else { return }
        if let index = jobs.firstIndex(where: { $0.id == job.id }) { jobs[index] = job }
        else { jobs.append(job); jobs.sort { $0.createdAt > $1.createdAt } }
    }

    func generate(_ kind: Workspace, _ api: StudioAPI) {
        guard !submitting, valid(kind) else { return }
        let swapping = kind == .video && swap
        let reference = swapping ? character : frame
        let draft = GenerationDraft(prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                                    seed: !seed.isEmpty ? seed : nil,
                                    imageBase64: kind == .video ? reference?.base64 : nil,
                                    numFrames: kind == .video && numFrames != 124 ? numFrames : nil,
                                    sourceVideoBase64: swapping ? sourceVideo?.base64 : nil,
                                    quality: kind == .video && quality != "standard" ? quality : nil,
                                    resolution: kind == .video && resolution != "auto" ? resolution : nil,
                                    swapStrength: swapping ? strength : nil)
        submitting = true
        error = nil
        Task {
            defer { submitting = false }
            do {
                // Persist only a fingerprint and UUID. An ambiguous POST can be retried after relaunch.
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                let digest = SHA256.hash(data: try encoder.encode(draft)).map { String(format: "%02x", $0) }.joined()
                let slot = "pending.\(kind.rawValue).\(digest)"
                let defaults = UserDefaults.standard
                let key = defaults.string(forKey: slot).flatMap(UUID.init(uuidString:)) ?? UUID()
                defaults.set(key.uuidString, forKey: slot)
                let job = try await api.generate(kind, draft: draft, key: key)
                defaults.removeObject(forKey: slot)
                update(job)
                selected = job.id
            } catch { self.error = error.localizedDescription }
        }
    }

    var validSeed: Bool {
        seed.isEmpty || (seed.count <= 19 && seed.utf8.allSatisfy { (48...57).contains($0) } && Int64(seed) != nil)
    }
    func valid(_ kind: Workspace) -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !validSeed || (kind == .video && resolution != "auto" && !resolutionEnabled) { return false }
        if kind == .video && quality == "turbo" && !turboEnabled { return false }
        if kind == .video && swap && (sourceVideo == nil || character == nil) { return false }
        return !text.isEmpty && text.unicodeScalars.count <= 4000 && (kind != .video || videoEnabled)
    }

    func remove(_ job: Job, _ api: StudioAPI) async {
        do {
            try await api.delete(job)
            deleted.insert(job.id)
            jobs.removeAll { $0.id == job.id }
            if selected == job.id { selected = jobs.first?.id }
        } catch { self.error = error.localizedDescription }
    }

    func save(_ job: Job, kind: Workspace, api: StudioAPI, exportHeight: Int? = nil) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let suffix = exportHeight.map { "-\($0)p" } ?? ""
        let panel = NSSavePanel()
        panel.allowedContentTypes = kind == .video ? [.mpeg4Movie] : [.png]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = "\(job.id.uuidString.lowercased())\(suffix).\(kind == .video ? "mp4" : "png")"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try await api.download(job, kind: kind, to: url, exportHeight: exportHeight) }
        catch { self.error = error.localizedDescription }
    }
}

struct StudioPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.allowsVideoFrameAnalysis = false
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

private struct VideoPreview: View {
    @ObservedObject var playback: VideoPlayback
    let failed: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let item = playback.player.currentItem {
                StudioPlayerView(player: playback.player)
                    .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { status in
                        if status == .failed && playback.player.currentItem === item { failed() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                   object: item).receive(on: DispatchQueue.main)) { _ in
                        if playback.player.currentItem === item { failed() }
                    }
            }
            if playback.canEnableSound {
                Button { playback.toggleSound() } label: {
                    Label(playback.sound ? "Mute preview" : "Play sound on built-in output",
                          systemImage: playback.sound ? "speaker.slash" : "speaker.wave.2")
                }.controlSize(.small)
            } else {
                Text("Silent preview").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct MediaPreview: View {
    let job: Job
    let kind: Workspace
    let api: StudioAPI
    var thumbnail = false
    @State private var image: NSImage?
    @State private var playback: VideoPlayback?
    @State private var failed = false
    @State private var revision = 0

    var body: some View {
        Group {
            if failed {
                Button("Reload preview") { revision += 1 }
            } else if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).accessibilityLabel(job.prompt)
            } else if let playback {
                VideoPreview(playback: playback) {
                    playback.stop()
                    self.playback = nil
                    failed = true
                }
            } else { StudioProgress() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { playback?.stop(); playback = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            playback?.stop()
        }
        .task(id: revision) {
            failed = false
            do {
                if kind == .video && !thumbnail {
                    let loaded = try await VideoPlayback.load(job, api: api)
                    try Task.checkCancellation()
                    playback = loaded
                    return
                }
                let url = try await api.link(job, kind: kind)
                if kind == .video {
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 240, height: 180)
                    let (frame, _) = try await generator.image(at: .zero)
                    try Task.checkCancellation()
                    image = NSImage(cgImage: frame, size: .zero)
                } else {
                    let (data, response) = try await URLSession.studioMedia.data(from: url)
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                          let decoded = NSImage(data: data) else { throw StudioError("Image unavailable.") }
                    try Task.checkCancellation()
                    image = decoded
                }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

private extension URLSession {
    static let studioMedia = URLSession(configuration: .ephemeral)
}

struct GenerationView: View {
    let kind: Workspace
    let api: StudioAPI
    @ObservedObject var library: MediaLibrary
    @State private var confirmDelete: Job?
    @State private var refresh = 0
    @State private var query = ""

    private var visibleJobs: [Job] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return library.jobs.filter {
            (!library.gallery || $0.status == .completed) && (term.isEmpty || $0.prompt.localizedCaseInsensitiveContains(term))
        }
    }

    private var selected: Job? { library.jobs.first { $0.id == library.selected } }

    var body: some View {
        GeometryReader { geometry in
            content(width: geometry.size.width)
        }
    }

    private func content(width: CGFloat) -> some View {
        let inset: CGFloat = 24
        let formWidth: CGFloat = 324
        let gap: CGFloat = 20
        let minimumPreviewWidth: CGFloat = 300
        let sideBySide = width >= 2 * inset + formWidth + gap + minimumPreviewWidth
        let layout = sideBySide ? AnyLayout(HStackLayout(alignment: .top, spacing: gap))
                                : AnyLayout(VStackLayout(alignment: .leading, spacing: gap))
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                layout {
                    form.frame(width: sideBySide ? formWidth : nil)
                    preview.frame(minWidth: 0, maxWidth: .infinity)
                }
                if let error = library.error {
                    HStack {
                        Text(error).foregroundStyle(Color.studioWarning).textSelection(.enabled)
                        Button("Refresh") { library.error = nil; refresh += 1 }
                    }
                }
                history
                if library.loading { StudioProgress() }
                else if library.more { Button("Load older jobs") { Task { await library.load(kind, api, next: true) } } }
            }.padding(inset)
        }
        .task(id: refresh) { await library.load(kind, api) }
        .background {
            ForEach(library.jobs.filter { $0.status.active }) { job in
                Color.clear.task(id: refresh) {
                    var current = job
                    do {
                        while current.status.active && !Task.isCancelled {
                            current = try await api.status(current)
                            try Task.checkCancellation()
                            library.update(current)
                            if current.status.active { try await Task.sleep(for: .seconds(current.status == .unknown ? 20 : 3)) }
                        }
                    } catch { if !Task.isCancelled { library.error = error.localizedDescription } }
                }
            }
        }
        .alert("Delete this job?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
               presenting: confirmDelete) { job in
            Button("Delete", role: .destructive) { Task { await library.remove(job, api) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This removes the history entry and any stored media.") }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text("Recent \(kind == .video ? "videos" : "images")")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                HistorySearch(query: $query)
                Picker("View", selection: $library.gallery) {
                    Image(systemName: "list.bullet").accessibilityLabel("History").tag(false)
                    Image(systemName: "square.grid.2x2").accessibilityLabel("Gallery").tag(true)
                }.pickerStyle(.segmented).frame(width: 84).labelsHidden()
            }
            if visibleJobs.isEmpty && !library.loading {
                Text(query.isEmpty ? "No \(library.gallery ? "completed " : "")\(kind.rawValue.lowercased()) jobs yet." : "No matching prompts in loaded jobs.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 66)
                    .background(Color.studioInk.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
            }
            LazyVGrid(columns: library.gallery ? [GridItem(.adaptive(minimum: 165), spacing: 12)] : [GridItem(.flexible())], spacing: 9) {
                ForEach(visibleJobs) { job in
                    Button { library.selected = job.id } label: {
                        historyItem(job)
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(job.id == library.selected ? .isSelected : [])
                }
            }
        }
    }

    private func historyItem(_ job: Job) -> some View {
        let selected = job.id == library.selected
        let layout = library.gallery ? AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
                                     : AnyLayout(HStackLayout(spacing: 13))
        return layout {
            if library.gallery {
                MediaPreview(job: job, kind: kind, api: api, thumbnail: true)
                    .frame(height: 120).clipShape(RoundedRectangle(cornerRadius: 9))
            } else {
                Image(systemName: kind.symbol).foregroundStyle(Color.studioOlive)
                    .frame(width: 32, height: 32).background(Color.studioSidebar, in: RoundedRectangle(cornerRadius: 8))
            }
            Text(job.prompt).lineLimit(library.gallery ? 2 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 7) {
                Circle().fill(job.status == .failed ? Color.studioWarning : job.status.active ? Color.orange : Color.studioOlive)
                    .frame(width: 6, height: 6)
                Text(job.status.rawValue.capitalized)
                Text(job.createdAt.prefix(10)).foregroundStyle(.secondary)
            }.font(.system(size: 11)).fixedSize()
        }
        .padding(11).background(selected ? Color.studioSidebar : .studioPanel, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(selected ? Color.studioOlive.opacity(0.38) : .studioBorder) }
        .contentShape(Rectangle())
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label(kind == .video ? "Create video" : "Create image", systemImage: "slider.horizontal.3")
                .font(.system(size: 16, weight: .semibold))
            if kind == .video {
                Picker("Mode", selection: $library.swap) {
                    Text("Generate").tag(false)
                    Text("Character Swap").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            if library.swap {
                AttachmentPicker(label: "Source video", video: true, attachment: $library.sourceVideo, error: $library.error)
                Text("MP4 or MOV, 2–15 seconds, up to 24 MiB").font(.caption).foregroundStyle(.secondary)
                AttachmentPicker(label: "Character image", attachment: $library.character, error: $library.error)
                HStack {
                    Slider(value: $library.strength, in: 0.1...1, step: 0.1) { Text("Strength") }
                    Text(library.strength, format: .number.precision(.fractionLength(1))).monospacedDigit()
                }
                Text("Who should be replaced?").font(.headline)
            } else {
                Text(kind == .image ? "Prompt" : "Scene description").font(.headline)
            }
            TextEditor(text: $library.prompt).font(.system(size: 15)).scrollContentBackground(.hidden)
                .padding(9).frame(height: kind == .video ? 110 : 145)
                .background(Color.studioCanvas, in: RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topLeading) {
                    if library.prompt.isEmpty {
                        Text(library.swap ? "The person in the blue shirt…" : "Describe what you want to see…")
                            .foregroundStyle(.secondary).font(.system(size: 14)).padding(.horizontal, 14).padding(.vertical, 10)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.studioBorder).allowsHitTesting(false) }
                .accessibilityLabel(kind == .image ? "Image prompt" : "Scene description")
            if library.prompt.unicodeScalars.count > 4000 { Text("Use 4,000 characters or fewer.").foregroundStyle(Color.studioWarning) }
            if kind == .image {
                Button("Use sample prompt") { library.prompt = "A blue ceramic mug on a wooden table in soft morning light." }.buttonStyle(StudioButtonStyle())
                seedField
                if !library.validSeed { Text("Use a whole number from 0 through \(Int64.max.description).").foregroundStyle(Color.studioWarning) }
                Text("768 × 1152 · 35 steps · CFG 5.0").font(.caption).foregroundStyle(.secondary)
            } else {
                if !library.swap {
                    AttachmentPicker(label: "Starting frame", attachment: $library.frame, error: $library.error)
                }
                setting("Quality") {
                    Picker("Quality", selection: $library.quality) {
                        Text("Standard · 49 steps").tag("standard")
                        Text("Draft · 20 steps").tag("draft")
                        Text("Turbo · 8 steps").tag("turbo").disabled(!library.turboEnabled)
                    }.labelsHidden()
                }
                setting("Resolution") {
                    Picker("Resolution", selection: $library.resolution) {
                        Text("Automatic").tag("auto")
                        Text("480p").tag("480p")
                        Text("540p").tag("540p")
                        Text("720p").tag("720p")
                        Text("Native · 768p").tag("native")
                    }.disabled(!library.resolutionEnabled).labelsHidden()
                }
                if !library.resolutionEnabled {
                    Text("Custom sizes require the updated video worker.").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                setting("Duration") {
                    Picker("Duration", selection: $library.numFrames) {
                        ForEach([124, 192, 243, 294, 345], id: \.self) { frames in
                            Text("\((Double(frames) / 24).formatted(.number.rounded(rule: .toNearestOrAwayFromZero).precision(.fractionLength(0...1)))) seconds").tag(frames)
                        }
                    }.labelsHidden()
                }
                seedField
                if !library.validSeed { Text("Use a whole number from 0 through \(Int64.max.description).").foregroundStyle(Color.studioWarning) }
                Text(library.swap ? "Character Swap V1.5 · New audio" : "24 fps · Stereo MP4").font(.caption).foregroundStyle(.secondary)
                if !library.videoEnabled && !library.loading { Text("Enable video with QWEN_API_ENABLE_VIDEO=1 and restart Studio.").font(.caption) }
            }
            Button { library.generate(kind, api) } label: {
                Label(library.submitting ? "Submitting…" : "Generate \(kind.rawValue.lowercased())", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(StudioButtonStyle(primary: true)).disabled(library.submitting || !library.valid(kind))
        }.padding(19).studioSurface()
    }

    private func setting<Content: View>(_ label: String, @ViewBuilder field: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(label).frame(width: 76, alignment: .leading)
            field().frame(maxWidth: .infinity)
        }
    }

    private var seedField: some View {
        setting("Seed") {
            TextField("Random", text: $library.seed)
                .textFieldStyle(.roundedBorder).accessibilityLabel("Optional seed")
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Preview").font(.system(size: 16, weight: .semibold))
            if let job = selected {
                if job.status == .completed {
                    MediaPreview(job: job, kind: kind, api: api).id(job.id).frame(height: 325).background(Color.studioCanvas, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    VStack(spacing: 12) {
                        if job.status == .failed {
                            Image(systemName: "exclamationmark.circle").font(.title).foregroundStyle(Color.studioWarning)
                            Text("Generation failed").font(.headline)
                        } else {
                            StudioProgress()
                            Text(job.status == .unknown ? "Checking job status…" : "Generating \(kind.rawValue.lowercased())…")
                                .font(.headline)
                        }
                        if let message = job.error {
                            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }.padding(20).frame(maxWidth: .infinity, minHeight: 325)
                        .background(Color.studioCanvas, in: RoundedRectangle(cornerRadius: 12))
                }
                if let quality = job.quality { Text([quality.capitalized, job.resolution].compactMap { $0 }.joined(separator: " · ")).font(.caption) }
                if job.swapStrength != nil { Text("Character Swap V1.5").font(.caption) }
                Text(job.prompt).lineLimit(3).textSelection(.enabled)
                if let ms = job.inferenceDurationMs { Text("\(ms / 1000)s inference").font(.caption) }
                if let metrics = job.videoMetrics, let gpu = metrics.gpu {
                    DisclosureGroup("Generation details") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(gpu)
                            if let width = metrics.width, let height = metrics.height {
                                Text("\(width) × \(height) px")
                            }
                            if let steps = metrics.steps { Text("\(steps) steps") }
                            Text("Seed \(job.seed)").textSelection(.enabled)
                            if let load = metrics.load_seconds {
                                Text("Worker load \(load, specifier: "%.1f")s")
                            }
                            if let bytes = metrics.peak_cuda_bytes {
                                Text("Peak GPU allocation \(Double(bytes) / 1073741824, specifier: "%.1f") GiB")
                            }
                            if let bytes = metrics.peak_cuda_reserved_bytes {
                                Text("Peak GPU reservation \(Double(bytes) / 1073741824, specifier: "%.1f") GiB")
                            }
                            if let bytes = metrics.process_peak_rss_bytes {
                                Text("Worker peak RAM \(Double(bytes) / 1073741824, specifier: "%.1f") GiB")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.caption)
                }
                ViewThatFits {
                    HStack { actions(job) }
                    VStack(alignment: .leading) { actions(job) }
                }.controlSize(.large)
            } else if kind == .image, let path = Bundle.main.path(forResource: "baseline-sample", ofType: "png"),
                      let sample = NSImage(contentsOfFile: path) {
                Image(nsImage: sample).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 325)
                Text("Sample image").font(.caption).foregroundStyle(.secondary)
            } else { VStack(spacing: 12) {
                Image(systemName: "play.rectangle").font(.system(size: 32, weight: .light))
                    .foregroundStyle(Color.studioOlive).frame(width: 74, height: 74)
                    .background(Color.studioSidebar, in: Circle())
                Text("Your video will appear here.")
            }.foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 440)
                .background {
                    Canvas { context, size in
                        for x in stride(from: 12.0, to: size.width, by: 18) {
                            for y in stride(from: 12.0, to: size.height, by: 18) {
                                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.5, height: 1.5)),
                                             with: .color(.studioBorder))
                            }
                        }
                    }.background(Color.studioCanvas).clipShape(RoundedRectangle(cornerRadius: 12))
                } }
        }.padding(19).studioSurface()
    }

    @ViewBuilder private func actions(_ job: Job) -> some View {
        Button(job.status == .failed ? "Retry settings" : "Reuse settings") {
            if kind == .video {
                library.numFrames = job.numFrames ?? 124
                library.resolution = job.resolution ?? "auto"
                library.quality = job.quality ?? "standard"
                library.swap = job.swapStrength != nil
                library.strength = job.swapStrength ?? 1
                library.sourceVideo = nil
                library.character = nil
            }
            library.prompt = job.prompt; library.seed = job.seed; library.frame = nil
        }
        if job.status == .completed {
            if kind == .video {
                Menu(library.saving ? "Saving…" : "Download") {
                    Button("Original MP4") { Task { await library.save(job, kind: kind, api: api) } }
                    ForEach([720, 1080], id: \.self) { height in
                        Button("Export \(height)p on Mac") {
                            Task { await library.save(job, kind: kind, api: api, exportHeight: height) }
                        }
                    }
                }.disabled(library.saving)
            } else {
                Button("Download") { Task { await library.save(job, kind: kind, api: api) } }
            }
        }
        if !job.status.active { Button("Delete", role: .destructive) { confirmDelete = job } }
    }
}
