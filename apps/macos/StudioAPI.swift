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

struct VideoMetrics: Decodable {
    let gpu: String?
    let width, height, steps: Int?
    let peak_cuda_bytes, peak_cuda_reserved_bytes, process_peak_rss_bytes: Int?
    let load_seconds: Double?
}

struct Job: Decodable, Identifiable {
    let videoMetrics: VideoMetrics?
    let id: UUID
    let prompt, seed, createdAt: String
    let status: JobStatus
    let error: String?
    let quality: String?
    let resolution: String?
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
    var resolution: String?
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
                         key: UUID? = nil, query: [URLQueryItem] = []) async throws -> Data {
        var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        parts?.queryItems = query.isEmpty ? nil : query
        guard let url = parts?.url else { throw StudioError("Invalid API address.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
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
    func generate(_ kind: Workspace, draft: GenerationDraft, key: UUID) async throws -> Job {
        let data = try await request(kind == .video ? "api/videos" : "api/jobs", method: "POST",
                                     body: JSONEncoder().encode(draft), key: key)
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
    struct VideoConfig: Decodable {
        let enabled: Bool
        let turbo: Bool?
        let resolution: Bool?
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
    func download(_ job: Job, kind: Workspace, to destination: URL, exportHeight: Int? = nil) async throws {
        let url = try await link(job, kind: kind, download: true)
        let (temp, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { throw StudioError("Download failed. Try again for a fresh link.") }
        let files = FileManager.default
        let converted = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer {
            try? files.removeItem(at: temp)
            if exportHeight != nil { try? files.removeItem(at: converted) }
        }
        if let exportHeight {
            try await VideoExport.upscale(temp, to: converted, height: exportHeight)
        }
        let result = exportHeight == nil ? temp : converted
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: result)
        } else {
            try files.moveItem(at: result, to: destination)
        }
    }
}
