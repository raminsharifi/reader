#if DEBUG || PHONON_PROFILE
import Foundation
import FoundationModels
import PDFKit
import ReaderCore
import UIKit

/// Exercises shipping parsers, storage and native models in an isolated smoke directory.
@MainActor
enum DebugSmoke {
    static func runIfRequested() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--integration-smoke") else { return }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Smoke", isDirectory: true)
        var report: [String] = []
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            if arguments.contains("--check-caramel") {
                let assets = VoiceAssets(root: support.deletingLastPathComponent().appendingPathComponent("Phonon/Models"))
                let output = support.appendingPathComponent("caramel.txt")
                func log(_ message: String) throws {
                    report.append(message)
                    try report.joined(separator: "\n").write(to: output, atomically: true, encoding: .utf8)
                }
                for profile in [VoiceProfile.caramel, .caramel8, .caramel4] {
                    try log("Testing \(profile.rawValue)")
                    let engine = LocalInference()
                    let samples = FootprintSamples()
                    let sampler = Task {
                        while !Task.isCancelled {
                            samples.record()
                            try await Task.sleep(for: .milliseconds(25))
                        }
                    }
                    defer { sampler.cancel() }
                    do {
                        for voice in ["caramel-2-female", "caramel-2-male"] {
                            let start = ProcessInfo.processInfo.systemUptime
                            let wave = try await engine.synthesize("A yellow ferry crossed the bay.", profile: profile,
                                                                  voice: voice, assets: assets)
                            let duration = ProcessInfo.processInfo.systemUptime - start
                            let seconds = Double(wave.samples.count) / 96000
                            try check(wave.sampleRate == 48000 && (1...8).contains(seconds) &&
                                      wave.samples.contains { $0 != 0 }, "non-silent Caramel-2 speech")
                            try wave.data.write(to: support.appendingPathComponent("\(profile.caramelBits!)-\(voice).wav"))
                            try log("PASS \(voice) \(seconds)s in \(duration)s. \(samples.summary)")
                        }
                        await engine.releaseCache()
                        #if PHONON_PROFILE
                        try log(try await streaming(profile, assets: assets, support: support))
                        #endif
                    } catch {
                        await engine.releaseCache()
                        try log("FAIL " + error.localizedDescription)
                    }
                }
                try log("Complete")
                return
            }
            let disk = LibraryDisk(root: support.appendingPathComponent("Library", isDirectory: true))
            let fixture = support.appendingPathComponent("fixture.epub")
            let epub = LibraryBook(format: .epub, title: "Fixture")
            try disk.stage(fixture, for: epub)
            let publication = try Documents.open(epub, disk: disk)
            try check(publication.book.title == "Editorial Fixture", "EPUB metadata")
            try check(publication.book.sections.count == 2, "EPUB spine")
            try check(publication.book.contents.last?.position == Position(section: 1, sentence: 1), "EPUB fragment navigation")
            report.append("PASS EPUB metadata, spine, nested anchor")

            let bounds = CGRect(x: 0, y: 0, width: 600, height: 800)
            let pdfData = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
                context.beginPage()
                ("Readable PDF sentence." as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 34)])
                context.beginPage()
                let scan = UIGraphicsImageRenderer(size: bounds.size).image { render in
                    UIColor.white.setFill()
                    render.fill(bounds)
                    ("Optical reading works." as NSString).draw(at: CGPoint(x: 50, y: 180), withAttributes: [.font: UIFont.systemFont(ofSize: 34)])
                }
                scan.draw(in: bounds)
            }
            var pdf = LibraryBook(format: .pdf, title: "PDF Smoke")
            try FileManager.default.createDirectory(at: disk.folder(pdf.id), withIntermediateDirectories: true)
            try pdfData.write(to: disk.source(pdf))
            let raw = try Documents.open(pdf, disk: disk)
            try check(raw.book.sections.count == 2 && raw.book.search("Readable").count == 1, "PDF text extraction")
            try check(raw.book.sections[1].sentences.isEmpty && raw.cover != nil, "PDF cover and scanned page")
            pdf.recognizedPages[1] = try Documents.recognizePDF(at: disk.source(pdf), page: 1)
            pdf.position = Position(section: 1)
            pdf.annotations = [Annotation(kind: .bookmark, position: pdf.position)]
            var index = LibraryIndex()
            index.items = [pdf, epub]
            try disk.save(index)
            let resumed = try disk.load()
            let reopened = try Documents.open(resumed.items[0], disk: disk)
            try check(reopened.book.sections[1].sentences.joined().contains("Optical reading works"), "PDF Vision OCR")
            try check(resumed.items[0].position.section == 1 && resumed.items[0].annotations.count == 1, "library persistence")
            report.append("PASS PDF extraction, scanned-page Vision OCR, saved position and bookmark")

            let assets = VoiceAssets(root: support.appendingPathComponent("Models", isDirectory: true))
            let engine = LocalInference()
            let empty = VoiceAssets(root: support.appendingPathComponent("Missing"))
            do {
                _ = try await engine.synthesize("Offline", profile: .battery, voice: "default", assets: empty)
                throw ReaderFailure.message("Missing voice was accepted.")
            } catch let failure as ReaderFailure where failure.localizedDescription.contains("Download") {
                report.append("PASS missing local model reports download guidance")
            }
            for (profile, voice) in [(VoiceProfile.battery, "default"), (.studio, "alba")] {
                let samples = FootprintSamples()
                let monitor = Task {
                    while !Task.isCancelled {
                        samples.record()
                        try await Task.sleep(for: .milliseconds(100))
                    }
                }
                defer { monitor.cancel() }
                report.append(try await benchmark(profile, assets: assets))
                report.append(try await streaming(profile, assets: assets, support: support))
                let first = try await engine.synthesize("The book is open to a new page.", profile: profile, voice: voice, assets: assets)
                let second = try await engine.synthesize("This is another short sentence.", profile: profile, voice: voice, assets: assets)
                for audio in [first, second] {
                    try check(audio.sampleRate == 24000 && audio.channels == 1 &&
                              audio.samples.count > 4800 && audio.samples.contains { $0 != 0 }, "non-silent local PCM")
                }
                let url = support.appendingPathComponent(profile == .studio ? "studio.wav" : "battery.wav")
                let writer = try WaveFileWriter(url: url)
                try writer.append(first)
                try writer.append(second)
                try writer.finish()
                let exported = try PCM16Wave(data: Data(contentsOf: url))
                try check(exported.samples.count == first.samples.count + second.samples.count, "combined WAV export")
                let adjusted = support.appendingPathComponent(profile == .studio ? "studio-fast.wav" : "battery-fast.wav")
                try AudioExport.adjustSpeed(of: url, to: adjusted, speed: 1.5)
                let faster = try PCM16Wave(data: Data(contentsOf: adjusted))
                try check(faster.samples.count < exported.samples.count && faster.samples.contains { $0 != 0 }, "speed-adjusted export")
                report.append("PASS \(profile.rawValue): two non-silent sentences, session reuse, WAV export at 1.0× and 1.5×")
                if profile == .studio && assets.installed(.studio, voice: "anna") {
                    let anna = try await engine.synthesize("The lighthouse is across the bay.", profile: .studio, voice: "anna", assets: assets)
                    try check(anna.samples.count > 4800 && anna.samples.contains { $0 != 0 }, "Anna voice switch")
                    report.append("PASS PocketTTS Anna non-silent PCM after switching from Alba")
                }
                samples.record()
                report.append("PROFILE \(profile.rawValue) \(samples.summary)")
                await engine.releaseCache()
            }
            if arguments.contains("--check-assistant") {
                if #available(iOS 26.0, *), SystemLanguageModel.default.isAvailable {
                    let started = ContinuousClock.now
                    var first: Duration?
                    var answer = ""
                    try await IntelligenceView.respond(
                        to: "Which color was the ferry? Answer with just the color.",
                        passage: "A yellow ferry left the pier after lunch."
                    ) { snapshot in
                        if first == nil && !snapshot.isEmpty { first = started.duration(to: .now) }
                        answer = snapshot
                    }
                    try check(answer.localizedCaseInsensitiveContains("yellow"), "Reading Assistant response")
                    report.append("PASS Reading Assistant local answer, first update \(first ?? .zero), total \(started.duration(to: .now))")
                } else {
                    report.append("SKIP Reading Assistant system model unavailable")
                }
            }
            if arguments.indices.contains(flag + 1), !arguments[flag + 1].hasPrefix("--") {
                let base = arguments[flag + 1]
                let server = SpeechClient()
                let catalog = try await server.catalog(base, known: [:])
                try check(catalog.entries.first?.id == "fixture/voice", "loopback catalog")
                let remote = try await server.configure(base, model: "fixture/voice", known: [:]) { _, _ in }
                var preferences = Preferences()
                preferences.profile = .server
                preferences.serverURL = base
                preferences.serverModel = remote
                let player = Narration(service: SpeechRender(server: server, models: assets))
                var finished = false
                var failure: Error?
                player.onAdvance = { finished = true; return false }
                player.onError = { failure = $0 }
                player.play(title: "Simulator smoke", passage: "A remote test sentence.", next: nil,
                            preferences: preferences, continuation: false)
                let deadline = ContinuousClock.now + .seconds(12)
                while !finished && failure == nil && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                if let failure { throw failure }
                try check(finished && player.phase == .stopped, "remote AVAudioPlayer completion")
                report.append("PASS Homelab loopback catalog, model setup, and remote WAV playback completion")
            }
        } catch {
            report.append("FAIL " + error.localizedDescription)
        }
        try? (report.joined(separator: "\n") + "\n").write(to: support.appendingPathComponent("results.txt"),
                                                               atomically: true, encoding: .utf8)
    }

    // Includes the entire process, its UI and loaded assets. Short spikes between
    // samples can be missed. Simulator values describe the host process only.
    private final class FootprintSamples {
        private var peak: UInt64 = 0
        private var thermal = 0
        private var count = 0

        func record() {
            thermal = max(thermal, ProcessInfo.processInfo.thermalState.rawValue)
            var info = task_vm_info_data_t()
            var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
            let capacity = Int(size)
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size)
                }
            }
            if status == KERN_SUCCESS {
                count += 1
                peak = max(peak, info.phys_footprint)
            }
        }

        var summary: String {
            let memory = count > 0 ? "\(peak / 1_048_576) MiB" : "unavailable"
            let names = ["nominal", "fair", "serious", "critical"]
            return "sampled process peak \(memory) (\(count) samples), highest thermal state \(names.indices.contains(thermal) ? names[thermal] : "unknown")"
        }
    }

    // The same external observation works with the original whole-WAV player.
    private static func benchmark(_ profile: VoiceProfile, assets: VoiceAssets) async throws -> String {
        let lines = [
            "The ferry arrived at noon.",
            "Two gulls wheeled above the pier while the passengers stepped ashore.",
            "Across the harbour, a red boat drifted past the lighthouse and disappeared into a bank of fog.",
            "The bell rang twice.",
            "Then the water was still."
        ]
        var preferences = Preferences()
        preferences.profile = profile
        let service = SpeechRender(server: SpeechClient(), models: assets)
        let player = Narration(service: service)
        var failure: Error?
        player.onError = { failure = $0 }
        defer { player.stop() }
        var starts = [Int]()
        var elapsed = 0.0
        var audio = 0.0
        for line in [lines[2]] + lines {
            let start = ProcessInfo.processInfo.systemUptime
            player.play(title: "Timing", passage: line, next: nil, preferences: preferences, continuation: false)
            while player.phase == .loading && ProcessInfo.processInfo.systemUptime - start < 15 {
                try await Task.sleep(for: .milliseconds(2))
            }
            if let failure { throw failure }
            try check(player.phase == .playing && !player.usingFallback, "local playback start")
            starts.append(Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded()))
            player.stop()
        }
        for line in lines {
            let start = ProcessInfo.processInfo.systemUptime
            let wave = try await service.render(line, preferences: preferences)
            elapsed += ProcessInfo.processInfo.systemUptime - start
            audio += Double(wave.samples.count) / 48000
        }
        return "TIMING \(profile.rawValue) play-to-playing ms [fresh session, 5 warm] \(starts), unpaced seconds \(elapsed), audio seconds \(audio), RTF \(elapsed / audio)"
    }

    private static func streaming(_ profile: VoiceProfile, assets: VoiceAssets, support: URL) async throws -> String {
        let service = SpeechRender(server: SpeechClient(), models: assets)
        let player = Narration(service: service)
        var preferences = Preferences()
        preferences.profile = profile
        let lines = ["The ferry arrived at noon.", "The bell rang twice.", "Then the water was still."]
        let long = String(repeating: "Across the harbour a red boat drifted past the lighthouse, ", count: 8)
        var failure: Error?
        var boundaries = [Int]()
        var peak = 0
        var drains = 0
        var started = 0.0
        player.onError = { failure = $0 }
        player.onAdvance = { [weak player] in
            guard let player else { return false }
            boundaries.append(Int((ProcessInfo.processInfo.systemUptime - started) * 1000))
            let index = boundaries.count
            peak = player.streamStats.peak
            drains = player.streamStats.drains
            guard index < lines.count else { return false }
            player.play(title: "Smoke", passage: lines[index], next: lines.indices.contains(index + 1) ? lines[index + 1] : nil,
                        preferences: preferences, continuation: true)
            return true
        }
        defer { player.stop() }
        func waitForStart() async throws {
            let deadline = ContinuousClock.now + .seconds(15)
            while player.phase == .loading && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            if let failure { throw failure }
            try check(player.phase == .playing && !player.usingFallback, "local streaming started")
        }
        player.play(title: "Smoke", passage: long, next: long, preferences: preferences, continuation: false)
        try await waitForStart()
        try check(!player.streamStats.done, "playback began before synthesis completed")
        try await Task.sleep(for: .milliseconds(250))
        let skip = ProcessInfo.processInfo.systemUptime
        player.stop()
        let stopMS = Int((ProcessInfo.processInfo.systemUptime - skip) * 1000)
        // Supersede another in-flight request before the model returns its first event.
        player.play(title: "Smoke", passage: long, next: nil, preferences: preferences, continuation: false)
        try await Task.sleep(for: .milliseconds(5))
        player.play(title: "Smoke", passage: lines[0], next: lines[1], preferences: preferences, continuation: false)
        try await waitForStart()
        let restartMS = Int((ProcessInfo.processInfo.systemUptime - skip) * 1000)
        player.pause()
        try await Task.sleep(for: .milliseconds(220))
        try check(player.phase == .paused && boundaries.isEmpty, "no stale or paused advances")
        player.setSpeed(1.5)
        started = ProcessInfo.processInfo.systemUptime
        player.resume()
        let deadline = ContinuousClock.now + .seconds(30)
        while player.phase != .stopped && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        if let failure { throw failure }
        try check(boundaries.count == lines.count && player.phase == .stopped, "three playback boundaries")
        try check(zip([0] + boundaries, boundaries).allSatisfy { $1 - $0 > 200 }, "separate played-back boundaries")
        try check((1...10).contains(peak), "bounded PCM queue")
        let url = support.appendingPathComponent("incremental.wav")
        var progress = 0.0
        try await AudioExport.render(url, sentences: lines, preferences: preferences, service: service) { progress = $0 }
        let export = try PCM16Wave(data: Data(contentsOf: url))
        try check(progress == 1 && export.samples.count > 48000 && export.samples.contains { $0 != 0 }, "incremental export")
        return "PASS \(profile.rawValue) streamed before EOF, stop \(stopMS) ms, restart \(restartMS) ms, pause/resume, played boundaries \(boundaries) ms, peak \(peak) buffers, drains during generation \(drains), incremental export"
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ description: String) throws {
        if !condition() { throw ReaderFailure.message(description) }
    }
}
#endif
