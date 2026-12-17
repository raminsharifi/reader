import Foundation
import ReaderCore
import XCTest

final class SpeechClientTests: XCTestCase {
    func testAudioCppCatalogAndConfiguredSynthesis() async throws {
        let client = makeClient()
        let base = "https://test.invalid/audio"
        let catalog = try await client.catalog(base, known: ["phonon": "Phonon", "unloaded": "Studio"])
        XCTAssertEqual(catalog.backend, "cpu")
        XCTAssertEqual(catalog.entries.map(\.id), ["phonon", "unloaded"])
        XCTAssertEqual(catalog.entries.last?.sizeMB, 85)
        let model = try await client.configure(base, model: "phonon", known: [:]) { _, _ in }
        XCTAssertEqual(model.engine, .audioCpp)
        XCTAssertEqual(model.voices, ["default", "alba"])
        let audio = try await client.synthesize(base, model: model, voice: "alba", text: "Test paragraph.")
        XCTAssertEqual(try PCM16Wave(data: audio).sampleRate, 24000)
    }

    func testInstalledFirstThenHardwareFitAndRelease() async throws {
        let result = try await makeClient().catalog("https://test.invalid/fit", known: [
            "tiny_31m_q8": "Tiny", "large_7b_f16": "Large", "medium_500m_q8": "Medium"
        ])
        XCTAssertEqual(result.entries.map(\.id), ["large_7b_f16", "tiny_31m_q8", "medium_500m_q8"])
        XCTAssertEqual(result.entries.first?.fit.label, "Low memory")
        XCTAssertEqual(result.entries[1].fit.release, "2026-01-03")
        XCTAssertFalse(result.entries[1].fit.estimatedRelease)
        XCTAssertEqual(result.entries[1].fit.sizeMB, 63)
        XCTAssertTrue(result.entries[1].fit.estimatedSize)
        XCTAssertGreaterThan(result.entries[1].fit.score, result.entries[2].fit.score)
    }

    func testFastAPIVoicesAndSynthesis() async throws {
        let client = makeClient()
        let base = "https://test.invalid/fast"
        let model = try await client.configure(base, model: "caramel", known: [:]) { _, _ in }
        XCTAssertEqual(model.engine, .fastAPI)
        XCTAssertEqual(model.voices, ["default", "warm"])
        let audio = try await client.synthesize(base, model: model, voice: "warm", text: "Test paragraph.")
        XCTAssertEqual(try PCM16Wave(data: audio).samples.count, 6)
    }

    private func makeClient() -> SpeechClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureSpeechProtocol.self]
        return SpeechClient(session: URLSession(configuration: config))
    }
}

private final class FixtureSpeechProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "test.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let status: Int
        let data: Data
        switch (request.httpMethod, url.path) {
        case ("GET", "/fit/health"):
            (status, data) = json(#"{"backend":"cuda","vram_mb":2048,"ui_management":true}"#)
        case ("GET", "/fit/v1/models"):
            (status, data) = json(#"{"data":[{"id":"large_7b_f16","task":"tts","mode":"offline"}]}"#)
        case ("GET", "/fit/v1/ui/models/package-sizes"):
            (status, data) = json(#"{"data":[{"id":"medium_500m_q8","load_target":true},{"id":"tiny_31m_q8","load_target":true,"release_date":"2026-01-03"}]}"#)
        case ("GET", "/audio/health"):
            (status, data) = json(#"{"backend":"cpu","ui_management":true}"#)
        case ("GET", "/audio/v1/models"):
            (status, data) = json(#"{"data":[{"id":"phonon","task":"tts","mode":"offline"},{"id":"asr","task":"asr","mode":"offline"}]}"#)
        case ("GET", "/audio/v1/ui/models/package-sizes"):
            (status, data) = json(#"{"data":[{"id":"unloaded","load_target":{"family":"pocket_tts"},"total_bytes":89128960}]}"#)
        case ("GET", "/audio/v1/audio/voices"):
            (status, data) = json(#"{"voices":["default","alba"]}"#)
        case ("POST", "/fast/api/speech/model"):
            (status, data) = json(#"{"repo":"caramel","device":"mlx","voices":["default","warm"]}"#)
        case ("POST", "/audio/v1/audio/speech"), ("POST", "/fast/api/speech/tts"):
            (status, data) = (200, try! PCM16Wave(sampleRate: 24000, samples: Data([1, 0, 2, 0, 3, 0])).data)
        default:
            (status, data) = json(#"{"detail":"Not found"}"#, status: 404)
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private func json(_ text: String, status: Int = 200) -> (Int, Data) { (status, Data(text.utf8)) }
}
