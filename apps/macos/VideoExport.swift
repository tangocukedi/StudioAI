import Foundation

enum VideoExport {
    // Fit the original aspect ratio inside a landscape or portrait HD frame.
    static func upscale(_ input: URL, to output: URL, height: Int) async throws {
        guard height == 720 || height == 1080 else { throw StudioError("Unsupported export size.") }
        let paths = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        guard let path = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw StudioError("Install FFmpeg with Homebrew to export HD video.")
        }
        let long = height * 16 / 9
        let box = "if(gt(iw,ih),\(long),\(height))"
        let tall = "if(gt(ih,iw),\(long),\(height))"
        let scale = "scale='\(box)':'\(tall)':force_original_aspect_ratio=decrease:force_divisible_by=2:flags=lanczos"
        let filter = "\(scale),setsar=1,pad='\(box)':'\(tall)':(ow-iw)/2:(oh-ih)/2"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-nostdin", "-v", "error", "-n", "-protocol_whitelist", "file",
                             "-f", "mov", "-i", input.path, "-map", "0:v:0", "-map", "0:a:0?",
                             "-map_metadata", "-1", "-vf", filter, "-c:v", "libx264", "-crf", "17",
                             "-pix_fmt", "yuv420p", "-c:a", "copy", "-movflags", "+faststart", output.path]
        process.standardError = FileHandle.nullDevice
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { finished in
                if finished.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: StudioError("HD export failed. The original video is unchanged."))
                }
            }
            do { try process.run() }
            catch { continuation.resume(throwing: error) }
        }
    }
}
