import Foundation

enum Workspace: String, CaseIterable, Identifiable {
    case chat = "Chat", image = "Image", video = "Video"
    var id: Self { self }
    var symbol: String {
        switch self { case .chat: "bubble.left"; case .image: "photo"; case .video: "film" }
    }
    var model: String {
        switch self { case .chat: "Qwen4-35B-A3B"; case .image: "Qwen Image 2.1"; case .video: "MiniMax H3" }
    }
}

enum JobStatus: String, Codable {
    case submitting = "SUBMITTING", pending = "PENDING", unknown = "UNKNOWN", completed = "COMPLETED", failed = "FAILED"
    var active: Bool { self != .completed && self != .failed }
}

struct Job: Decodable, Identifiable {
    let id: UUID
    let prompt, seed, createdAt: String
    let status: JobStatus
    let error: String?
    let quality: String?
    let swapStrength: Double?
    let numFrames: Int?
    let inferenceDurationMs: Int?
    var path: String { "api/jobs/\(id.uuidString.lowercased())" }
}

struct GenerationDraft: Encodable, Equatable {
    let prompt: String
    var seed: String?
    var imageBase64: String?
    var numFrames: Int?
    var sourceVideoBase64: String?
    var quality: String?
    var swapStrength: Double?
}

struct ChatExchange: Encodable {
    let prompt: String
    let imageBase64: String?
    let answer: String
}

struct ChatRequest: Encodable {
    let prompt: String
    let imageBase64: String?
    let history: [ChatExchange]
}

struct ChatReply: Decodable {
    enum Status: String, Decodable { case pending = "PENDING", completed = "COMPLETED", failed = "FAILED" }
    let status: Status
    let text, error: String?
    let truncated: Bool
}

struct StudioError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct StudioAPI: Sendable {
    let base: URL
    // Keep prompts and signed links out of the shared on-disk response cache.
    private let session = URLSession(configuration: .ephemeral)

    private func request(_ path: String, method: String = "GET", body: Data? = nil,
                         key: UUID? = nil, confirmedCents: Int? = nil, query: [URLQueryItem] = []) async throws -> Data {
        var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        parts?.queryItems = query.isEmpty ? nil : query
        guard let url = parts?.url else { throw StudioError("Invalid API address.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let confirmedCents {
            request.setValue(String(confirmedCents), forHTTPHeaderField: "X-Confirmed-Video-Cents")
        }
        if let key { request.setValue(key.uuidString, forHTTPHeaderField: "Idempotency-Key") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw StudioError("Invalid API response.") }
        guard (200..<300).contains(http.statusCode) else {
            struct Detail: Decodable { let detail: String }
            if http.statusCode == 413 { throw StudioError("This request exceeds the upload limit. Try a smaller attachment or start a new chat.") }
            let detail = try? JSONDecoder().decode(Detail.self, from: data)
            throw StudioError(detail?.detail ?? "The local API returned HTTP \(http.statusCode).")
        }
        return data
    }

    func ask(_ question: ChatRequest) async throws -> String {
        struct Ticket: Decodable { let id: String }
        let data = try await request("api/chat", method: "POST", body: JSONEncoder().encode(question))
        return try JSONDecoder().decode(Ticket.self, from: data).id
    }
    func reply(_ ticket: String) async throws -> ChatReply {
        try await JSONDecoder().decode(ChatReply.self, from: request("api/chat/\(ticket)"))
    }
    func generate(_ kind: Workspace, draft: GenerationDraft, key: UUID, confirmedCents: Int? = nil) async throws -> Job {
        let data = try await request(kind == .video ? "api/videos" : "api/jobs", method: "POST",
                                     body: JSONEncoder().encode(draft), key: key, confirmedCents: confirmedCents)
        return try JSONDecoder().decode(Job.self, from: data)
    }
    func history(_ kind: Workspace, offset: Int) async throws -> [Job] {
        let data = try await request("api/jobs", query: [
            URLQueryItem(name: "kind", value: kind.rawValue.lowercased()),
            URLQueryItem(name: "offset", value: String(offset)), URLQueryItem(name: "limit", value: "20")
        ])
        return try JSONDecoder().decode([Job].self, from: data)
    }
    func status(_ job: Job) async throws -> Job {
        try await JSONDecoder().decode(Job.self, from: request(job.path))
    }
    struct VideoBudget: Decodable {
        let limitCents, spentCents, confirmCents: Int
        let estimates: [String: [String: Int]]
        var remaining: Int { max(0, limitCents - spentCents) }
    }

    func videoBudget() async throws -> VideoBudget {
        try await JSONDecoder().decode(VideoBudget.self, from: request("api/videos/budget"))
    }

    func saveBudget(_ cents: Int) async throws {
        _ = try await request("api/videos/budget", method: "PUT",
                              query: [URLQueryItem(name: "limitCents", value: String(cents))])
    }

    struct VideoConfig: Decodable {
        let enabled: Bool
        let turbo: Bool?
    }
    func videoConfig() async throws -> VideoConfig {
        try await JSONDecoder().decode(VideoConfig.self, from: request("api/videos/config"))
    }
    func delete(_ job: Job) async throws { _ = try await request(job.path, method: "DELETE") }
    func link(_ job: Job, kind: Workspace, download: Bool = false) async throws -> URL {
        struct Link: Decodable { let imageUrl, videoUrl: URL? }
        let data = try await request("\(job.path)/\(kind.rawValue.lowercased())-url",
                                     query: download ? [URLQueryItem(name: "download", value: "true")] : [])
        let link = try JSONDecoder().decode(Link.self, from: data)
        guard let url = kind == .video ? link.videoUrl : link.imageUrl, url.scheme == "https",
              url.host?.hasSuffix(".r2.cloudflarestorage.com") == true else { throw StudioError("Invalid media URL.") }
        return url
    }
    func download(_ job: Job, kind: Workspace, to destination: URL) async throws {
        let url = try await link(job, kind: kind, download: true)
        let (temp, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { throw StudioError("Download failed. Try again for a fresh link.") }
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: temp)
        } else {
            try files.moveItem(at: temp, to: destination)
        }
    }
}
