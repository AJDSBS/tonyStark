import Foundation

/// Options that change how Tony Stark responds to a particular body, none of which change what the gestures mean.
public struct AccessibilityOptions: Codable, Equatable {
    public enum Stabilization: String, Codable, CaseIterable {
        /// No tremor handling.
        case off
        /// Watch the aim point and steady the cursor when a tremor shows.
        case auto
        /// Always steady the cursor as for a clear tremor.
        case strong
    }

    public var stabilization: Stabilization
    /// Multiplies every gesture hold time: 1 is the default, 2 gives a slow or tiring hand twice as long.
    public var timeScale: Double
    /// Hold the pointer still to click, instead of opening the palm.
    public var dwellClick: DwellConfig?
    /// Reach every command with one hand; gestures that need two are left out.
    public var oneHanded: Bool
    /// No look-ahead: the cursor never moves ahead of the hand.
    public var reduceMotion: Bool
    /// A larger, higher-contrast pointer ring.
    public var largeTarget: Bool
    /// Announce status changes to VoiceOver.
    public var announce: Bool

    public init(stabilization: Stabilization = .auto, timeScale: Double = 1, dwellClick: DwellConfig? = nil, oneHanded: Bool = false,
                reduceMotion: Bool = false, largeTarget: Bool = false, announce: Bool = false) {
        self.stabilization = stabilization; self.timeScale = timeScale; self.dwellClick = dwellClick; self.oneHanded = oneHanded
        self.reduceMotion = reduceMotion; self.largeTarget = largeTarget; self.announce = announce
    }
}

/// Everything about how one person uses Tony Stark that is not a calibration: which grammar, their accessibility
/// options, and the poses as their own hand makes them.
public struct InteractionProfile: Codable, Equatable {
    public enum Grammar: String, Codable {
        /// One gesture per command; what new users get.
        case unified
        /// Also keeps the older duplicate shortcuts, for people who learned them.
        case extended
    }

    public var grammar: Grammar
    public var accessibility: AccessibilityOptions
    public var pose: PersonalPoseProfile
    /// Keep adjusting the pose thresholds from poses recognized with confidence.
    public var adaptsToUser: Bool

    public init(grammar: Grammar = .unified, accessibility: AccessibilityOptions = AccessibilityOptions(),
                pose: PersonalPoseProfile = .standard, adaptsToUser: Bool = true) {
        self.grammar = grammar; self.accessibility = accessibility; self.pose = pose; self.adaptsToUser = adaptsToUser
    }

    public static let standard = InteractionProfile()

    /// Every gesture on, no tremor handling, nothing learned: the behavior of the engine before profiles existed.
    public static let legacy = InteractionProfile(grammar: .extended, accessibility: AccessibilityOptions(stabilization: .off), adaptsToUser: false)

    public var gestureOptions: GestureOptions {
        GestureOptions(timeScale: accessibility.timeScale, extraShortcuts: grammar == .extended && !accessibility.oneHanded,
                       oneHanded: accessibility.oneHanded)
    }
}

extension CursorSmoothingConfig {
    /// The display gain the standard settings were tuned at: the bench maps the middle 80% of the camera onto
    /// 76% of the display.
    static let referenceGain = 0.95

    /// The settings for this user, this calibration and this moment. A mapping that turns a small hand movement into
    /// a large cursor movement (a small hand range on a big screen) multiplies tracker noise by the same factor, so the
    /// filter is firmer to keep the cursor as steady on screen. A tremor, seen or declared, lowers the cutoff further and
    /// makes the filter slower to trust a fast-looking movement, because a shake looks like speed to it.
    public func adapted(gain: Double, tremor: Double, reduceMotion: Bool) -> CursorSmoothingConfig {
        var out = self
        let relative = max(0.25, gain / Self.referenceGain)
        if relative > 1.05 {
            out.filter.minCutoff *= max(0.4, 1 / relative)
            out.filter.deadSpeed *= relative
        }
        let t = min(1, max(0, tremor))
        out.filter.minCutoff *= 1 - 0.6 * t
        out.filter.beta *= 1 - 0.8 * t
        out.filter.derivativeCutoff = filter.derivativeCutoff - (filter.derivativeCutoff - 1.5) * t
        out.filter.deadSpeed *= 1 + 3 * t
        if reduceMotion { out.prediction.enabled = false }
        return out
    }
}
