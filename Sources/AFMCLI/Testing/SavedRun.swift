import ArgumentParser
import Foundation
import FoundationModelEvaluation

struct SavedRun: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    /// Always true so far. Lets a later version save a run that was stopped early.
    let complete: Bool
    let environment: RunEnvironment
    let suite: PromptSuite
    /// One list per case in `suite`, holding one record per repeat.
    let runs: [[RunRecord]]

    init(environment: RunEnvironment, suite: PromptSuite, runs: [[RunRecord]]) {
        version = Self.currentVersion
        complete = true
        self.environment = environment
        self.suite = suite
        self.runs = runs
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        try requireVersion(version, supported: Self.currentVersion, of: "Saved run")
        complete = try container.decode(Bool.self, forKey: .complete)
        environment = try container.decode(RunEnvironment.self, forKey: .environment)
        suite = try container.decode(PromptSuite.self, forKey: .suite)
        runs = try container.decode([[RunRecord]].self, forKey: .runs)
        guard complete, runs.count == suite.cases.count, let repeats = runs.first?.count, repeats > 0,
              runs.allSatisfy({ $0.count == repeats }),
              runs.joined().allSatisfy({ ($0.response == nil) != ($0.failure == nil) }) else {
            throw ValidationError("the saved run is incomplete")
        }
    }

    static func load(from path: String) throws -> Self {
        let text = try readFileInput(path: path, optionName: "saved run").value
        do {
            try AFMJSONDuplicateKeyPreflight.validate(text, source: path)
            return try JSONDecoder().decode(Self.self, from: Data(text.utf8))
        } catch {
            throw ValidationError("Could not read saved run \(expandedPathString(path)): \(promptFileErrorDescription(error))")
        }
    }

    /// Saved runs hold prompts and responses, so only the owner may read them.
    /// If the file cannot be put in place, the run stays in a temporary file, because it may be impossible to repeat.
    func write(to path: String) throws {
        let destination = URL(fileURLWithPath: expandedPathString(path))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        let temporary = [destination.deletingLastPathComponent(), FileManager.default.temporaryDirectory]
            .map { $0.appending(path: ".afm-\(UUID().uuidString)") }
            .first {
                FileManager.default.createFile(atPath: $0.path, contents: data, attributes: [.posixPermissions: 0o600])
            }
        guard let temporary else { throw ValidationError("Could not write \(destination.path)") }
        // Unlike rename, link fails when another run has saved to the same path in the meantime.
        guard link(temporary.path, destination.path) == 0 else {
            throw ValidationError("Could not write \(destination.path). The run is kept in \(temporary.path)")
        }
        unlink(temporary.path)
    }
}

/// afm's own copy of these fields, so that a saved run stays readable when the Kit's types change.
struct RunEnvironment: Codable, Equatable, Sendable {
    var operatingSystem: String
    var operatingSystemBuild: String?
    var device: String?
    var modelVariant: String?
    var contextSize: Int?
    var locale: String

    init(_ fingerprint: FoundationModelRuntimeFingerprint) {
        operatingSystem = "\(fingerprint.operatingSystemName) \(fingerprint.operatingSystemVersion)"
        operatingSystemBuild = fingerprint.operatingSystemBuild
        device = fingerprint.deviceModelIdentifier
        modelVariant = fingerprint.modelVariant
        contextSize = fingerprint.contextSize
        locale = fingerprint.localeIdentifier
    }

    var summary: String {
        [
            operatingSystem + (operatingSystemBuild.map { " (\($0))" } ?? ""),
            device, modelVariant, contextSize.map { "context \($0)" }
        ].compactMap(\.self).joined(separator: ", ")
    }
}

struct RunRecord: Codable, Equatable, Sendable {
    var response: String?
    /// The Kit's error category as text. A later category must not make this file unreadable.
    var failure: String?
    var failureDetail: String?
    var inputTokens: Int?
    var outputTokens: Int?
}
