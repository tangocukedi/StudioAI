import SwiftUI
import UniformTypeIdentifiers

extension Color {
    static let studioAccent = Color(red: 0.77, green: 0.98, blue: 0)
    static let studioCanvas = Color(red: 0.976, green: 0.98, blue: 0.969)
    static let studioPanel = Color.white
    static let studioSidebar = Color(red: 0.932, green: 0.943, blue: 0.918)
    static let studioInk = Color(red: 0.14, green: 0.16, blue: 0.12)
    static let studioOlive = Color(red: 0.27, green: 0.35, blue: 0.10)
    static let studioWarning = Color(red: 0.55, green: 0.25, blue: 0.07)
    static let studioBorder = studioInk.opacity(0.12)
}

struct Attachment {
    let name: String
    let base64: String

    @MainActor static func choose(video: Bool) async throws -> Attachment? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = video ? [.mpeg4Movie, .quickTimeMovie] : [.jpeg, .png, .webP]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try await read(url, video: video)
    }

    private static func read(_ url: URL, video: Bool) async throws -> Attachment {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = (video ? 24 : 4) * 1024 * 1024
        guard let data = try file.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit
        else { throw StudioError(video ? "Choose an MP4 or MOV up to 24 MiB." : "Choose a nonempty JPEG, PNG, or WebP up to 4 MiB.") }
        return Attachment(name: url.lastPathComponent, base64: data.base64EncodedString())
    }
}

struct AttachmentPicker: View {
    let label: String
    var video = false
    @Binding var attachment: Attachment?
    @Binding var error: String?
    var body: some View {
        HStack {
            Button {
                Task {
                    do {
                        if let picked = try await Attachment.choose(video: video) { attachment = picked; error = nil }
                    } catch { self.error = error.localizedDescription }
                }
            } label: { Label(attachment?.name ?? label, systemImage: "paperclip").lineLimit(1) }
            if attachment != nil {
                Button { attachment = nil } label: { Image(systemName: "xmark.circle") }
                    .accessibilityLabel("Remove attachment")
            }
        }
    }
}

struct WorkspaceView: View {
    let api: StudioAPI
    @State private var workspace = Workspace.chat
    @StateObject private var chat = ChatSession()
    @StateObject private var images = MediaLibrary()
    @StateObject private var videos = MediaLibrary()

    @AppStorage("compactSidebar") private var collapsed = false

    var body: some View {
        GeometryReader { geometry in
            let compact = collapsed || geometry.size.width < 910
            HStack(spacing: 0) {
                VStack(spacing: 5) {
                    HStack(spacing: 9) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                        if !compact {
                            Text("Studio").font(.system(size: 21, weight: .bold)).tracking(-0.7)
                            Spacer()
                        }
                    }.padding(.horizontal, compact ? 0 : 8).frame(height: 72).padding(.bottom, 16)
                    ForEach(Array(Workspace.allCases.enumerated()), id: \.element) { index, tab in
                        WorkspaceLink(tab: tab, compact: compact, shortcut: String(index + 1), selection: $workspace)
                    }
                    Spacer()
                    if geometry.size.width >= 910 {
                        Button { collapsed.toggle() } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "sidebar.left").font(.system(size: 15))
                                if !compact { Text("Collapse sidebar").lineLimit(1); Spacer(minLength: 0) }
                            }.padding(10).contentShape(Rectangle())
                        }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
                            .accessibilityLabel(collapsed ? "Expand sidebar" : "Collapse sidebar")
                            .help("Toggle sidebar (⌃⌘S)").keyboardShortcut("s", modifiers: [.control, .command])
                    }
                }
                .padding(.horizontal, compact ? 10 : 14).padding(.bottom, 14)
                .frame(width: compact ? 64 : 196)
                .background(Color.studioSidebar)
                VStack(spacing: 0) {
                    HStack(spacing: 14) {
                        Text(workspace.rawValue).font(.system(size: 20, weight: .semibold)).tracking(-0.5)
                        Label(workspace.model, systemImage: "cpu")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Color.studioInk.opacity(0.045), in: Capsule())
                        Spacer()
                        if workspace == .chat {
                            Button { chat.reset() } label: { Label("New chat", systemImage: "square.and.pencil") }
                                .buttonStyle(StudioButtonStyle()).keyboardShortcut("n", modifiers: .command)
                                .disabled(chat.turns.isEmpty && chat.prompt.isEmpty && chat.attachment == nil && !chat.busy && chat.ticket == nil && chat.error == nil)
                        }
                    }.padding(.horizontal, 28).frame(height: 72)
                    Rectangle().fill(Color.studioBorder).frame(height: 1)
                    switch workspace {
                    case .chat: ChatView(api: api, session: chat)
                    case .image: GenerationView(kind: .image, api: api, library: images).id(Workspace.image)
                    case .video: GenerationView(kind: .video, api: api, library: videos).id(Workspace.video)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.studioCanvas)
        .foregroundStyle(Color.studioInk)
        .tint(.studioOlive)
        .preferredColorScheme(.light)
    }
}
