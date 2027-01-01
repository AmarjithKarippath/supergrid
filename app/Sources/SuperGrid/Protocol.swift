import Foundation

// Wire format shared with the coordinator. Keep in sync with coordinator/src/protocol.ts.

nonisolated enum Tier: String, Codable, CaseIterable, Identifiable, Sendable, Comparable {
    case tiny, fast, smart, best

    var id: String { rawValue }

    var label: String {
        switch self {
        case .tiny: "Tiny"
        case .fast: "Fast"
        case .smart: "Smart"
        case .best: "Best"
        }
    }

    var rank: Int { Tier.allCases.firstIndex(of: self)! }

    static func < (a: Tier, b: Tier) -> Bool { a.rank < b.rank }
}

nonisolated struct WireMessage: Codable, Sendable, Hashable {
    var role: String  // "system", "user" or "assistant"
    var content: String
}

nonisolated struct ServedModel: Codable, Sendable {
    let tier: Tier
    let model: String
}

/// Every message from the coordinator (WebSocket frames and SSE events) has a `type`
/// plus a few optional fields, so one flat envelope decodes all of them.
nonisolated struct Envelope: Decodable, Sendable {
    let type: String
    let node_id: String?
    let job_id: String?
    let model: String?
    let tier: Tier?
    let messages: [WireMessage]?
    let max_tokens: Int?
    let temperature: Double?
    let text: String?
    let tokens: Int?
    let credits: Int?
    let message: String?
}

nonisolated struct AccountInfo: Codable, Sendable {
    let account_id: String
    var token: String?
    var credits: Int
    var earned: Int
    var spent: Int
}

nonisolated struct NetworkStats: Codable, Sendable {
    let nodes_online: Int
    let nodes_available: Int
    let tiers: [String: Int]
    let active_jobs: Int
}
