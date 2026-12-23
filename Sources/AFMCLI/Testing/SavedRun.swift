import ArgumentParser
import Foundation
import FoundationModelEvaluation

/// The records in the cassette are ordered by case, then by repeat.
struct SavedRun: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    let repeats: Int
    let suite: PromptSuite
    let cassette: FoundationModelTextGenerationCassette

    init(repeats: Int, suite: PromptSuite, cassette: FoundationModelTextGenerationCassette) {
        version = Self.currentVersion
        self.repeats = repeats
        self.suite = suite
        self.cassette = cassette
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        try requireVersion(version, supported: Self.currentVersion, of: "Saved run")
        repeats = try container.decode(Int.self, forKey: .repeats)
        suite = try container.decode(PromptSuite.self, forKey: .suite)
        cassette = try container.decode(FoundationModelTextGenerationCassette.self, forKey: .cassette)
        guard repeats > 0, cassette.records.count == repeats * suite.cases.count else {
            throw ValidationError("The saved run is incomplete.")
        }
    }

    func outcomes(forCaseAt index: Int) -> [FoundationModelRecordedGenerationOutcome] {
        cassette.records[(index * repeats)..<((index + 1) * repeats)].map(\.outcome)
    }

    static func load(from path: String) throws -> Self {
        let path = expandedPathString(path)
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        } catch {
            throw ValidationError("Could not read saved run \(path): \(promptFileErrorDescription(error))")
        }
    }

    /// Saved runs hold prompts and responses, so only the owner may read them.
    func write(to path: String) throws {
        let destination = URL(fileURLWithPath: expandedPathString(path))
        let temporary = destination.deletingLastPathComponent()
            .appending(path: ".\(destination.lastPathComponent).\(UUID().uuidString)")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard FileManager.default.createFile(
            atPath: temporary.path,
            contents: try encoder.encode(self),
            attributes: [.posixPermissions: 0o600]
        ), rename(temporary.path, destination.path) == 0 else {
            try? FileManager.default.removeItem(at: temporary)
            throw AFMRuntimeError.fileWriteFailed(destination.path)
        }
    }
}
