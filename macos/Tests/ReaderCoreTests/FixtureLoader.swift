import Foundation
import ReaderCore
import Testing

enum FixtureLoader {
    static func data(named name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
            throw FixtureError.missing(name)
        }
        return try Data(contentsOf: url)
    }

    static func decode<T: Decodable>(_ type: T.Type, named name: String) throws -> T {
        let raw = try data(named: name)
        return try ReaderJSON.makeDecoder().decode(type, from: raw)
    }
}

enum FixtureError: Error {
    case missing(String)
}
