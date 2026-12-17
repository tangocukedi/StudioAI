import AVKit

// Run with a synthetic silent AAC + H.264 clip. The preview owns only a test copy.
@main
struct VideoPlaybackCheck {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let files = FileManager.default
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let copy = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try files.copyItem(at: source, to: copy)
        defer { try? files.removeItem(at: copy) }
        let view = AVPlayerView(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
        let playback = try await VideoPlayback(url: copy, temporary: true)
        let player = playback.player
        view.player = player
        precondition(!playback.sound)
        let audioTracks = try await player.currentItem?.asset.loadTracks(withMediaType: .audio)
        precondition(audioTracks?.isEmpty == true)
        player.play()
        for index in 0..<3 {
            let target = player.currentTime().seconds + 0.3
            if index > 0 && playback.canEnableSound {
                playback.toggleSound()
                precondition(playback.sound == (index == 1))
                precondition(player.audioOutputDeviceUniqueID != nil)
            }
            for _ in 0..<50 {
                try await Task.sleep(for: .milliseconds(100))
                if player.currentTime().seconds > target { break }
            }
            precondition(player.currentTime().seconds > target)
            print("Playback passed, sound enabled = \(playback.sound)")
        }
        player.pause()
        await player.seek(to: .zero)
        precondition(player.currentTime().seconds < 0.1)
        view.player = nil
        playback.stop()
        precondition(player.currentItem == nil && !files.fileExists(atPath: copy.path))
        try Data("invalid video".utf8).write(to: copy)
        do {
            _ = try await VideoPlayback(url: copy)
            fatalError("Invalid video should fail to load")
        } catch {
            print("Invalid input rejected")
        }
    }
}
