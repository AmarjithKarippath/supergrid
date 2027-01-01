import Foundation

/// The one model the app runs for each tier. Users pick a tier, never a model name.
nonisolated struct ModelChoice: Sendable, Hashable, Identifiable {
    let tier: Tier
    let id: String  // Hugging Face repo, pre-converted for MLX
    let displayName: String
    let downloadGB: Double
    let minRAMGB: Int

    static let all: [ModelChoice] = [
        .init(tier: .tiny, id: "mlx-community/Qwen2.5-1.5B-Instruct-4bit",
              displayName: "Qwen 2.5 1.5B", downloadGB: 0.9, minRAMGB: 8),
        .init(tier: .fast, id: "mlx-community/Qwen2.5-7B-Instruct-4bit",
              displayName: "Qwen 2.5 7B", downloadGB: 4.3, minRAMGB: 16),
        .init(tier: .smart, id: "mlx-community/Qwen2.5-14B-Instruct-4bit",
              displayName: "Qwen 2.5 14B", downloadGB: 8.3, minRAMGB: 24),
        .init(tier: .best, id: "mlx-community/Qwen2.5-32B-Instruct-4bit",
              displayName: "Qwen 2.5 32B", downloadGB: 18.4, minRAMGB: 48),
    ]

    static func forTier(_ tier: Tier) -> ModelChoice {
        all.first { $0.tier == tier }!
    }

    /// The biggest model this Mac can run comfortably.
    static func recommended(ramGB: Int = Machine.ramGB) -> ModelChoice {
        all.last { ramGB >= $0.minRAMGB } ?? all[0]
    }

    /// Models this Mac is able to run, smallest first.
    static func runnable(ramGB: Int = Machine.ramGB) -> [ModelChoice] {
        all.filter { ramGB >= $0.minRAMGB }
    }
}

nonisolated enum Machine {
    static var ramGB: Int {
        Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded())
    }

    static var isAppleSilicon: Bool {
        #if arch(arm64)
            true
        #else
            false
        #endif
    }
}
