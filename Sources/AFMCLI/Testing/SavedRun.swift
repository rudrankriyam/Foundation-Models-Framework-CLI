import ArgumentParser
import Foundation
import FoundationModelEvaluation
import FoundationModelsKit

struct SavedRun: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    let fingerprint: FoundationModelRuntimeFingerprint
    let suite: PromptSuite
    /// One list per case in `suite`, holding one record per repeat.
    let runs: [[RunRecord]]

    init(fingerprint: FoundationModelRuntimeFingerprint, suite: PromptSuite, runs: [[RunRecord]]) {
        version = Self.currentVersion
        self.fingerprint = fingerprint
        self.suite = suite
        self.runs = runs
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        try requireVersion(version, supported: Self.currentVersion, of: "Saved run")
        fingerprint = try container.decode(FoundationModelRuntimeFingerprint.self, forKey: .fingerprint)
        suite = try container.decode(PromptSuite.self, forKey: .suite)
        runs = try container.decode([[RunRecord]].self, forKey: .runs)
        guard runs.count == suite.cases.count, let repeats = runs.first?.count, repeats > 0,
              runs.allSatisfy({ $0.count == repeats }) else {
            throw ValidationError("the saved run is incomplete")
        }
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

struct RunRecord: Codable, Equatable, Sendable {
    var response: String?
    var failure: FoundationModelErrorProjection.Category?
    var failureDetail: String?
    var inputTokens: Int?
    var outputTokens: Int?
}
