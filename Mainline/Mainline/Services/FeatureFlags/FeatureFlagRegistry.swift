import Foundation

/// The single hand-authored source of truth for Mainline's feature flags.
///
/// Add a flag only when it gates real code — never a placeholder. A flag with an
/// `experiment` ramps by percentage / A/B-splits; ramping is a release (edit the
/// weights, ship). See `docs/feature-flags.md`.
///
/// ```swift
/// FlagDefinition(
///     key: "new-deck-layout",
///     description: "Compact deck rows",
///     type: .boolean,
///     variants: ["off": .bool(false), "on": .bool(true)],
///     defaultVariant: "off",
///     experiment: FlagExperiment(enabled: true, arms: [
///         FlagExperimentArm(key: "off", weight: 90),
///         FlagExperimentArm(key: "on", weight: 10),
///     ]),
///     owner: "mthines",
///     tags: ["deck"]
/// )
/// ```
enum FeatureFlagRegistry {
    static let flags: [FlagDefinition] = [
        FlagDefinition(
            key: sessionReuseKey,
            description: "Continue a PR's recorded Claude Code / Amp / Agent0 session from the Run Prompt picker, when a capture hook recorded one, instead of always starting fresh",
            type: .boolean,
            variants: ["off": .bool(false), "on": .bool(true)],
            defaultVariant: "on",
            experiment: nil,
            owner: "mthines",
            tags: ["prompts", "sessions"]
        ),
    ]

    /// Gates "Continue session" in the Run Prompt picker and its Settings toggle.
    static let sessionReuseKey = "session-reuse"

    /// Resolved without a telemetry record: the Run Prompt picker reads it on every render.
    static var sessionReuseEnabled: Bool {
        if case .bool(true)? = FeatureFlagClient.shared.resolveWithoutRecording(sessionReuseKey).value { return true }
        return false
    }
}
