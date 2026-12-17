import AVFoundation
import ReaderCore

enum AudioExport {
    static func render(_ url: URL, sentences: [String], preferences: Preferences, service: SpeechRender,
                       report: @MainActor (Double) -> Void) async throws {
        var writer = try WaveFileWriter(url: url)
        var useServer = false
        defer { Task { await service.local.releaseCache() } }
        for (index, sentence) in sentences.enumerated() {
            try Task.checkCancellation()
            if preferences.profile.downloadable && !useServer {
                do {
                    let voice = preferences.localVoice
                    try await service.local.append(sentence, profile: preferences.profile, voice: voice,
                                                   assets: service.models, to: writer)
                } catch {
                    try Task.checkCancellation()
                    guard index == 0, preferences.fallbackAllowed, error is ReaderFailure else { throw error }
                    // Discard any partially written first sentence before a permitted retry.
                    writer = try WaveFileWriter(url: url)
                    useServer = true
                }
            }
            if useServer || !preferences.profile.downloadable {
                let wave = try await service.render(sentence, preferences: preferences, forceServer: useServer)
                try writer.append(wave)
            }
            await report(Double(index + 1) / Double(sentences.count))
        }
        try writer.finish()
    }

    static func adjustSpeed(of source: URL, to destination: URL, speed: Double) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let output = try AVAudioFile(forWriting: destination, settings: input.fileFormat.settings,
                                     commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.rate = Float(speed)
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        let capacity: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: capacity)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw ReaderFailure.message("Could not allocate the export audio buffer.")
        }
        player.scheduleFile(input, at: nil)
        try engine.start()
        player.play()
        defer { player.stop(); engine.stop() }
        let total = AVAudioFramePosition((Double(input.length) / speed).rounded(.up))
        var retries = 0
        while engine.manualRenderingSampleTime < total {
            try Task.checkCancellation()
            let frames = AVAudioFrameCount(min(Int64(capacity), total - engine.manualRenderingSampleTime))
            switch try engine.renderOffline(frames, to: buffer) {
            case .success:
                try output.write(from: buffer)
                retries = 0
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                retries += 1
                if retries > 16 { throw ReaderFailure.message("The export audio engine stopped producing samples.") }
            case .error:
                throw ReaderFailure.message("Could not apply playback speed to the exported audio.")
            @unknown default:
                throw ReaderFailure.message("Could not apply playback speed to the exported audio.")
            }
        }
    }
}
