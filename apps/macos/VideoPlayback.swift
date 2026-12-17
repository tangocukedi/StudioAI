import AVFoundation
import CoreAudio

// Route only this player. Never change the system output or silently switch to speakers.
enum PreviewAudio {
    static func builtInOutput() -> String? {
        var list = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr, size > 0 else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &devices) == noErr else { return nil }
        for device in devices {
            var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var transport: UInt32 = 0
            size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &transport) == noErr,
                  transport == kAudioDeviceTransportTypeBuiltIn else { continue }
            property.mSelector = kAudioDevicePropertyStreams
            property.mScope = kAudioObjectPropertyScopeOutput
            guard AudioObjectGetPropertyDataSize(device, &property, 0, nil, &size) == noErr, size > 0 else { continue }
            property.mSelector = kAudioDevicePropertyDeviceUID
            property.mScope = kAudioObjectPropertyScopeGlobal
            var uid: Unmanaged<CFString>?
            size = UInt32(MemoryLayout.size(ofValue: uid))
            if AudioObjectGetPropertyData(device, &property, 0, nil, &size, &uid) == noErr,
               let uid { return uid.takeRetainedValue() as String }
        }
        return nil
    }
}

@MainActor
final class VideoPlayback: ObservableObject {
    let player = AVPlayer()
    private let source: AVURLAsset
    private let temporaryFile: URL?
    private let silent = AVMutableComposition()
    private let output: String?
    @Published private(set) var sound = false
    var canEnableSound: Bool { output != nil }

    static func load(_ job: Job, api: StudioAPI) async throws -> VideoPlayback {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        do {
            try await api.download(job, kind: .video, to: file)
            try Task.checkCancellation()
            return try await VideoPlayback(url: file, temporary: true)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    deinit {
        if let temporaryFile { try? FileManager.default.removeItem(at: temporaryFile) }
    }

    init(url: URL, temporary: Bool = false) async throws {
        temporaryFile = temporary ? url : nil
        source = AVURLAsset(url: url)
        guard let track = try await source.loadTracks(withMediaType: .video).first,
              let video = silent.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw StudioError("Missing video track.") }
        // Muting still initializes Core Audio. Omit the audio track entirely.
        let (timeRange, transform) = try await track.load(.timeRange, .preferredTransform)
        try video.insertTimeRange(timeRange, of: track, at: .zero)
        video.preferredTransform = transform
        let audio = try? await source.loadTracks(withMediaType: .audio)
        output = audio?.isEmpty == false ? PreviewAudio.builtInOutput() : nil
        try Task.checkCancellation()
        player.replaceCurrentItem(with: AVPlayerItem(asset: silent))
    }

    func toggleSound() {
        guard let output else { return }
        let position = player.currentTime()
        let resume = player.rate != 0
        player.pause()
        sound.toggle()
        player.audioOutputDeviceUniqueID = output
        let item = AVPlayerItem(asset: sound ? source : silent)
        player.replaceCurrentItem(with: item)
        if position.isNumeric {
            player.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if resume { player.play() }
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let temporaryFile { try? FileManager.default.removeItem(at: temporaryFile) }
    }
}
