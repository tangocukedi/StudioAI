import SwiftUI
import UniformTypeIdentifiers

extension Color {
    static let studioAccent = Color(red: 0.77, green: 0.98, blue: 0)
    static let studioCanvas = Color(red: 0.97, green: 0.975, blue: 0.96)
    static let studioPanel = Color.white
    static let studioSidebar = Color(red: 0.92, green: 0.93, blue: 0.90)
    static let studioInk = Color(red: 0.14, green: 0.16, blue: 0.12)
    static let studioOlive = Color(red: 0.27, green: 0.35, blue: 0.10)
    static let studioWarning = Color(red: 0.55, green: 0.25, blue: 0.07)
    static let studioBorder = studioInk.opacity(0.26)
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

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 900
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                        if !compact { Text("Studio").font(.system(size: 22, weight: .semibold)).tracking(-0.8) }
                    }.padding(.bottom, 24)
                    ForEach(Workspace.allCases) { tab in
                        Button { workspace = tab } label: {
                            HStack(spacing: 12) {
                                Image(systemName: tab.symbol).frame(width: 20)
                                if !compact { Text(tab.rawValue); Spacer() }
                            }
                            .font(.system(size: 14, weight: .medium))
                            .frame(maxWidth: .infinity, minHeight: 37)
                            .padding(.horizontal, compact ? 0 : 10)
                            .foregroundStyle(workspace == tab ? Color.studioInk : .secondary)
                            .background(workspace == tab ? Color.studioOlive.opacity(0.14) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).help(tab.rawValue).accessibilityLabel(tab.rawValue)
                            .accessibilityAddTraits(workspace == tab ? .isSelected : [])
                    }
                    Spacer()
                }
                .padding(.horizontal, compact ? 10 : 15).padding(.top, 22)
                .frame(width: compact ? 62 : 166)
                .background(Color.studioSidebar)
                Divider()
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Text(workspace.rawValue).font(.system(size: 21, weight: .semibold)).tracking(-0.5)
                        Text(workspace.model).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        if workspace == .chat {
                            Button { chat.reset() } label: { Label("New chat", systemImage: "square.and.pencil") }
                                .disabled(chat.turns.isEmpty && chat.prompt.isEmpty && chat.attachment == nil && !chat.busy)
                        }
                    }.padding(.horizontal, 24).frame(height: 62)
                    Divider()
                    switch workspace {
                    case .chat: ChatView(api: api, session: chat)
                    case .image: GenerationView(kind: .image, api: api, library: images).id(Workspace.image)
                    case .video: GenerationView(kind: .video, api: api, library: videos).id(Workspace.video)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.studioCanvas)
        .tint(.studioOlive)
        .preferredColorScheme(.light)
    }
}
