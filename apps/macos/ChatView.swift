import SwiftUI

struct ConversationTurn: Identifiable {
    let id = UUID()
    let exchange: ChatExchange
    let filename: String?
    let truncated: Bool
}

@MainActor
final class ChatSession: ObservableObject {
    @Published var prompt = ""
    @Published var attachment: Attachment?
    @Published var error: String?
    @Published private(set) var turns: [ConversationTurn] = []
    @Published private(set) var busy = false
    @Published private(set) var ticket: String?
    private var work: Task<Void, Never>?
    var question: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    func send(_ api: StudioAPI) {
        guard !busy, ticket == nil, !question.isEmpty else { return }
        let request = ChatRequest(prompt: question, imageBase64: attachment?.base64, history: turns.map(\.exchange))
        busy = true
        error = nil
        work = Task {
            do {
                let id = try await api.ask(request)
                try Task.checkCancellation()
                ticket = id
                await poll(id, api)
            } catch { if !Task.isCancelled { self.error = error.localizedDescription; busy = false } }
        }
    }

    func checkStatus(_ api: StudioAPI) {
        guard let ticket, !busy else { return }
        busy = true
        error = nil
        work = Task { await poll(ticket, api) }
    }

    private func poll(_ id: String, _ api: StudioAPI) async {
        do {
            while !Task.isCancelled {
                let result = try await api.reply(id)
                try Task.checkCancellation()
                switch result.status {
                case .pending: try await Task.sleep(for: .seconds(3))
                case .completed:
                    guard let text = result.text, !text.isEmpty else { throw StudioError("Empty chat reply.") }
                    turns.append(ConversationTurn(exchange: ChatExchange(prompt: question, imageBase64: attachment?.base64,
                                                                          answer: text), filename: attachment?.name,
                                                  truncated: result.truncated))
                    prompt = ""; attachment = nil; ticket = nil; busy = false
                    return
                case .failed:
                    self.error = result.error ?? "Chat failed."
                    ticket = nil; busy = false
                    return
                }
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription; busy = false } }
    }

    func reset() {
        work?.cancel()
        turns = []; prompt = ""; attachment = nil; ticket = nil; busy = false; error = nil
    }
}

private struct Ribbon: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let ink = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.studioOlive, .studioInk, .studioOlive, .studioAccent]),
                startPoint: CGPoint(x: 0, y: h), endPoint: CGPoint(x: w, y: 0))
            for index in 0..<60 {
                let angle = CGFloat(index) * .pi / 30
                let x = w / 2 + 24 * cos(angle)
                let y = h / 2 + 19 * sin(angle) - 5 * cos(angle)
                let oval = Path(ellipseIn: CGRect(x: -27, y: -12, width: 54, height: 24))
                let transform = CGAffineTransform(translationX: x, y: y).rotated(by: angle * 1.5)
                context.stroke(oval.applying(transform), with: ink, lineWidth: 1.1)
            }
        }.frame(width: 108, height: 98).accessibilityHidden(true)
    }
}

private struct Bubble: View {
    let isUser: Bool
    let text: String
    var filename: String?
    var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 7) {
            HStack(spacing: 6) {
                if !isUser { Image(systemName: "sparkle").foregroundStyle(Color.studioOlive) }
                Text(isUser ? "You" : "Qwen").font(.system(size: 13, weight: .semibold))
                if !isUser {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Copy reply").accessibilityLabel("Copy reply")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.system(size: 15)).lineSpacing(4).textSelection(.enabled)
                if let filename { Label(filename, systemImage: "paperclip").font(.caption) }
            }
            .padding(.horizontal, isUser ? 16 : 0).padding(.vertical, isUser ? 12 : 0)
            .background(isUser ? Color.studioOlive.opacity(0.105) : .clear, in: RoundedRectangle(cornerRadius: 16))
        }
        .padding(isUser ? .leading : .trailing, 44)
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }
}

struct ChatView: View {
    let api: StudioAPI
    @ObservedObject var session: ChatSession
    @FocusState private var writing: Bool
    private var empty: Bool { session.turns.isEmpty && !locked }
    private var locked: Bool { session.busy || session.ticket != nil }

    var body: some View {
        VStack(spacing: 18) {
            if empty {
                Spacer(minLength: 0)
                ViewThatFits(in: .vertical) {
                    VStack(spacing: 16) { Ribbon(); title }.padding(.bottom, 10)
                    title
                    Color.clear.frame(height: 0)
                }
            } else {
                conversation
            }
            if let error = session.error {
                HStack {
                    Text(error).foregroundStyle(Color.studioWarning)
                    if session.ticket != nil { Button("Check status") { session.checkStatus(api) } }
                }
            }
            composer
            if empty {
                if session.prompt.isEmpty && session.attachment == nil {
                    HStack(spacing: 9) {
                        starter("Brainstorm", "lightbulb", "Help me brainstorm ideas for ")
                        starter("Refine a prompt", "wand.and.stars", "Refine this prompt while keeping the original intent. Here’s the draft — ")
                        starter("Plan a scene", "film", "Help me plan a shot-by-shot sequence for ")
                    }.buttonStyle(StudioButtonStyle())
                } else { Color.clear.frame(height: 31) }
                Spacer(minLength: 0)
            }
        }.frame(maxWidth: 710).padding(.horizontal, 30).padding(.bottom, 25)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: some View {
        Text("What’s on your mind?").font(.system(size: 35, weight: .semibold)).tracking(-1.2)
    }

    private func starter(_ title: String, _ icon: String, _ prompt: String) -> some View {
        Button { session.prompt = prompt; writing = true } label: { Label(title, systemImage: icon) }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField("Message Qwen…", text: $session.prompt, axis: .vertical)
                .font(.system(size: 16)).lineLimit(2...6).textFieldStyle(.plain).focused($writing).disabled(locked)
            HStack(spacing: 10) {
                AttachmentPicker(label: "Attach image", attachment: $session.attachment, error: $session.error)
                    .buttonStyle(StudioButtonStyle()).disabled(locked)
                Spacer()
                Text("⌘↩").font(.system(size: 12)).foregroundStyle(.secondary)
                Button { session.send(api) } label: {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color.white).frame(width: 36, height: 36)
                        .background(session.question.isEmpty || locked ? Color.studioInk.opacity(0.38) : Color.studioInk, in: Circle())
                        .contentShape(Circle())
                }.buttonStyle(.plain).accessibilityLabel("Send message").help("Send message (⌘Return)")
                    .keyboardShortcut(.return, modifiers: .command).disabled(session.question.isEmpty || locked)
            }
        }.padding(18).studioSurface(radius: 21)
            .shadow(color: Color.studioInk.opacity(0.045), radius: 18, y: 7)
            .overlay { RoundedRectangle(cornerRadius: 21).strokeBorder(Color.studioOlive.opacity(writing ? 0.42 : 0)).allowsHitTesting(false) }
    }

    private var conversation: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 26) {
                    ForEach(session.turns) { turn in
                        Bubble(isUser: true, text: turn.exchange.prompt, filename: turn.filename)
                        Bubble(isUser: false, text: turn.exchange.answer)
                        if turn.truncated { Text("This reply reached its output limit.").foregroundStyle(Color.studioWarning) }
                    }
                    if locked {
                        Bubble(isUser: true, text: session.question, filename: session.attachment?.name)
                    }
                    if session.busy {
                        HStack { StudioProgress(); Text("Waiting for Qwen…").foregroundStyle(.secondary); Spacer() }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }.padding(.top, 24).padding(.horizontal, 10)
            }
            .onAppear { scroll.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: session.turns.count) { _ in scroll.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: session.busy) { _ in scroll.scrollTo("bottom", anchor: .bottom) }
        }
    }
}
