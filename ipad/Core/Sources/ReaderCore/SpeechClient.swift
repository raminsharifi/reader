import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ServerModel: Codable, Equatable, Sendable {
    public enum Engine: String, Codable, Sendable { case audioCpp, fastAPI }
    public let id: String
    public let engine: Engine
    public let device: String
    public let voices: [String]
    public let managed: Bool
}

public struct ServerCatalog: Sendable {
    public struct Entry: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let loaded: Bool
        public let fit: ServerFit
        public var sizeMB: Int? { fit.estimatedSize ? nil : fit.sizeMB }
    }
    public let backend: String
    public let entries: [Entry]
}

public struct SpeechClient: Sendable {
    private let session: URLSession
    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 120
            self.session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        }
    }

    public static func normalize(_ value: String) throws -> String {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw ReaderFailure.message("Enter a Homelab server address.") }
        let plainHost = raw.prefix(while: { $0 != ":" && $0 != "/" })
        let dottedIPv4 = plainHost.split(separator: ".").count == 4 &&
            plainHost.split(separator: ".").allSatisfy { UInt8($0) != nil }
        let implicitScheme = dottedIPv4 || plainHost == "localhost" || plainHost.hasSuffix(".local") ? "http://" : "https://"
        let address = raw.contains("://") ? raw : implicitScheme + raw
        guard var components = URLComponents(string: address),
              ["https", "http"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw ReaderFailure.message("Enter an HTTP or HTTPS server URL without credentials, query, or fragment.")
        }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        guard let result = components.url?.absoluteString else { throw ReaderFailure.message("Invalid server URL.") }
        return result
    }

    public func catalog(_ base: String, known: [String: String]) async throws -> ServerCatalog {
        let health: [String: Any]
        do { health = try await json(base, "/health") }
        catch let error as HTTPError where error.status == 404 {
            health = try await json(base, "/api/speech/status")
        }
        let device = health["backend"] as? String ?? health["device"] as? String
            ?? health["requested_device"] as? String ?? "Homelab"
        let memory = ["vram_mb", "total_vram_mb", "memory_mb"].compactMap { health[$0] as? Int }.first { $0 >= 512 }
        func entry(_ id: String, installed: Bool, package: [String: Any] = [:]) -> ServerCatalog.Entry {
            let name = id == "naklecha/caramel-2" ? "Caramel 2 · English (MLX)" : known[id] ?? id
            let size = ["total_bytes", "size_bytes", "download_bytes"].compactMap { package[$0] as? Int }
                .first { $0 >= 524288 }.map { Int((Double($0) / 1048576).rounded()) }
            let release = ["release_date", "released_at"].compactMap { package[$0] as? String }.first { !$0.isEmpty }
            return .init(id: id, name: name, loaded: installed,
                         fit: ServerFit(id: id, name: name, backend: device, memoryMB: memory, sizeMB: size, release: release))
        }
        func ranked(_ entries: [ServerCatalog.Entry]) -> ServerCatalog {
            ServerCatalog(backend: device, entries: entries.sorted {
                if $0.loaded != $1.loaded { return $0.loaded }
                if $0.fit.score != $1.fit.score { return $0.fit.score > $1.fit.score }
                if $0.name == $1.name { return $0.id < $1.id }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            })
        }
        do {
            let active = try await models(base)
            let managed = health["ui_management"] as? Bool == true
            var entries = Dictionary(uniqueKeysWithValues: Set(active).map {
                ($0, entry($0, installed: true))
            })
            if managed, let packages = try? await json(base, "/v1/ui/models/package-sizes") {
                for package in packages["data"] as? [[String: Any]] ?? [] {
                    guard let id = package["id"] as? String, known[id] != nil,
                          let target = package["load_target"], !(target is NSNull),
                          (target as? Bool) != false else { continue }
                    let installed = entries[id]?.loaded == true || package["installed"] as? Bool == true
                    entries[id] = entry(id, installed: installed, package: package)
                }
            }
            return ranked(Array(entries.values))
        } catch let error as HTTPError where error.status == 404 {
            let listed = health["loaded_models"] as? [[String: Any]] ?? []
            var repos = Set(listed.compactMap { $0["repo"] as? String })
            if let repo = health["repo"] as? String { repos.insert(repo) }
            return ranked(repos.map { entry($0, installed: true) })
        }
    }

    public func configure(_ base: String, model requested: String, known: [String: String],
                          progress: @Sendable (String, Double?) async -> Void) async throws -> ServerModel {
        do {
            await progress("Loading model", nil)
            let value = try await json(base, "/api/speech/model", body: ["repo": requested], timeout: 1800)
            guard let repo = value["repo"] as? String, !repo.isEmpty else {
                throw ReaderFailure.message("The server returned an invalid speech model.")
            }
            let voices = value["voices"] as? [String] ?? []
            return ServerModel(id: repo, engine: .fastAPI, device: value["device"] as? String ?? "Homelab",
                               voices: voices.isEmpty ? ["default"] : voices, managed: false)
        } catch let error as HTTPError where error.status == 404 {
            let health = try await json(base, "/health")
            let available = try await models(base)
            let id = requested.isEmpty ? available.first ?? "gradium_phonon_31m_en_q8_0" : requested
            let managed = health["ui_management"] as? Bool == true && known[id] != nil
            if !available.contains(id) {
                guard managed else { throw ReaderFailure.message("This model is unavailable on the server.") }
                try await install(base, id: id, progress: progress)
            }
            await progress("Testing voice", nil)
            let response = try await json(base, "/v1/audio/voices", query: ["model": id])
            let voices = response["voices"] as? [String] ?? []
            let model = ServerModel(id: id, engine: .audioCpp, device: health["backend"] as? String ?? "Homelab",
                                    voices: ["default"] + voices.filter { $0 != "default" }, managed: managed)
            _ = try await synthesize(base, model: model, voice: "default", text: "Ready to read.")
            return model
        }
    }

    public func synthesize(_ base: String, model: ServerModel, voice: String, text: String) async throws -> Data {
        let data: Data
        switch model.engine {
        case .fastAPI:
            data = try await request(base, "/api/speech/tts", body: [
                "repo": model.id, "text": text, "voice": voice, "lang": "en", "speed": 1.0
            ])
        case .audioCpp:
            var body = ["model": model.id, "input": text, "response_format": "wav"]
            if voice != "default" { body["voice"] = voice }
            do {
                data = try await request(base, "/v1/audio/speech", body: body)
            } catch let error as HTTPError where model.managed && [400, 404].contains(error.status) {
                guard try await !models(base).contains(model.id) else { throw error }
                try await register(base, id: model.id)
                data = try await request(base, "/v1/audio/speech", body: body)
            }
        }
        _ = try PCM16Wave(data: data)
        return data
    }

    private func install(_ base: String, id: String,
                         progress: @Sendable (String, Double?) async -> Void) async throws {
        let active = ["queued", "running", "cancelling"]
        func status() async throws -> [String: Any] {
            try await json(base, "/v1/ui/models/install-status", query: ["id": id])
        }
        var job = try await status()
        if !active.contains(job["state"] as? String ?? "") && (job["state"] as? String) != "complete" {
            do {
                job = try await json(base, "/v1/ui/models/install", body: ["id": id])
            } catch let error as HTTPError where [400, 409].contains(error.status) {
                job = try await status()
            }
        }
        let deadline = ContinuousClock.now + .seconds(7200)
        while active.contains(job["state"] as? String ?? "") {
            guard ContinuousClock.now < deadline else { throw ReaderFailure.message("The server is still downloading the model.") }
            let percent = (job["progress_percent"] as? Double).flatMap { (0...100).contains($0) ? $0 / 100 : nil }
            await progress("Installing on server", percent)
            try await Task.sleep(for: .milliseconds(750))
            job = try await status()
        }
        guard (job["state"] as? String) == "complete" else {
            throw ReaderFailure.message(job["message"] as? String ?? "Server installation failed.")
        }
        await progress("Loading model", nil)
        try await register(base, id: id)
    }

    private func register(_ base: String, id: String) async throws {
        _ = try await request(base, "/v1/models/load", body: ["id": id, "package_id": id, "task": "tts", "mode": "offline"])
    }

    private func models(_ base: String) async throws -> [String] {
        let value = try await json(base, "/v1/models")
        guard let entries = value["data"] as? [[String: Any]] else {
            throw ReaderFailure.message("The speech server returned an invalid model list.")
        }
        return entries.compactMap { row in
            guard row["task"] as? String == "tts", row["mode"] as? String == "offline" else { return nil }
            return row["id"] as? String
        }
    }

    private func json(_ base: String, _ path: String, query: [String: String] = [:],
                      body: [String: Any]? = nil, timeout: Double = 120) async throws -> [String: Any] {
        let data = try await request(base, path, query: query, body: body, timeout: timeout)
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ReaderFailure.message("The speech server returned an invalid response.")
        }
        return value
    }

    private func request(_ base: String, _ path: String, query: [String: String] = [:],
                         body: [String: Any]? = nil, timeout: Double = 120) async throws -> Data {
        let endpoint = try Self.normalize(base) + path
        guard var components = URLComponents(string: endpoint) else { throw ReaderFailure.message("Invalid server URL.") }
        if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = components.url else { throw ReaderFailure.message("Invalid server URL.") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ReaderFailure.message("The speech server did not return an HTTP response.")
        }
        guard (200...299).contains(http.statusCode) else {
            throw HTTPError(status: http.statusCode)
        }
        return data
    }

    private struct HTTPError: LocalizedError {
        var status: Int
        var errorDescription: String? { "The speech server returned HTTP \(status)." }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
