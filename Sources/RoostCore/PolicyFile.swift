import Foundation

/// Result of loading root-owned `policy.json`. A missing or unreadable file
/// yields built-in defaults, `ownerUID = nil` (root only), and `policy_missing`.
public struct PolicyLoad: Equatable, Sendable {
    public var policy: Policy
    public var ownerUID: UInt32?
    public var missing: Bool

    public init(policy: Policy, ownerUID: UInt32?, missing: Bool) {
        self.policy = policy
        self.ownerUID = ownerUID
        self.missing = missing
    }

    /// Surfaces on the status snapshot as problem `policy_missing`.
    public var problemCode: String? {
        missing ? "policy_missing" : nil
    }
}

/// On-disk policy document. `load` clamps to the hard bounds (≤ 24 h, ≥ 5%).
public struct PolicyFile: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var maxDurationSeconds: TimeInterval
    public var minFloorPercent: Int
    public var ownerUID: UInt32?

    public init(
        schemaVersion: Int = RoostCore.schemaVersion,
        maxDurationSeconds: TimeInterval,
        minFloorPercent: Int,
        ownerUID: UInt32?
    ) {
        self.schemaVersion = schemaVersion
        self.maxDurationSeconds = maxDurationSeconds
        self.minFloorPercent = minFloorPercent
        self.ownerUID = ownerUID
    }

    public init(policy: Policy, ownerUID: UInt32?) {
        let clamped = policy.clamped()
        self.init(
            maxDurationSeconds: clamped.maxDuration,
            minFloorPercent: clamped.minFloor,
            ownerUID: ownerUID
        )
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case maxDurationSeconds = "max_duration_s"
        case minFloorPercent = "min_floor_pct"
        case ownerUID = "owner_uid"
    }

    public func makePolicy() -> Policy {
        var policy = Policy()
        policy.maxDuration = maxDurationSeconds
        policy.minFloor = minFloorPercent
        return policy.clamped()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(Int(maxDurationSeconds.rounded()), forKey: .maxDurationSeconds)
        try container.encode(minFloorPercent, forKey: .minFloorPercent)
        try container.encodeIfPresent(ownerUID, forKey: .ownerUID)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Missing or unreadable policy yields built-in defaults and `missing = true`.
    public static func load(
        from url: URL,
        fileManager: FileManager = .default
    ) -> PolicyLoad {
        let defaults = PolicyLoad(policy: Policy().clamped(), ownerUID: nil, missing: true)
        guard
            fileManager.isReadableFile(atPath: url.path)
                || fileManager.fileExists(atPath: url.path)
        else {
            return defaults
        }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(PolicyFile.self, from: data)
            return PolicyLoad(
                policy: decoded.makePolicy(),
                ownerUID: decoded.ownerUID,
                missing: false
            )
        } catch {
            return defaults
        }
    }
}
