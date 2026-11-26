import Foundation

/// Builds one named user scenario for the bench tool's --user-debug.
public enum UniversalDebug {
    public static func scenario(_ name: String, _ user: SyntheticUser, _ random: inout SeededRandom) -> Scenario {
        switch name {
        case "sweep": return UserScenarios.sweep(user, &random)
        case "targets": return UserScenarios.targets(user, &random)
        case "click": return UserScenarios.click(user, &random)
        case "dwell": return UserScenarios.dwell(user, &random)
        default:
            if let spec = ScenarioSpec.all.first(where: { $0.name.hasSuffix(name) }), let profile = Optional(user.sensor) { return spec.make(profile, &random) }
            return UserScenarios.holdStill(user, &random)
        }
    }

    public static func summary(_ run: RunResult) -> String {
        "jitter \(Metrics.jitterRMS(run) ?? -1) latency \(Metrics.latencyMs(run) ?? -1)"
    }
}
