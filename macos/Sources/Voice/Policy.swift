import Foundation
import Intent
import Perception

/// Whether the face tracker can currently say anything about presence.
public enum FaceCameraStatus: Equatable, Sendable {
    case running
    /// The camera is stopped, covered, denied, or no face tracker is installed.
    case unavailable
}

/// How voice and face presence combine before a command may run.
///
/// | Mode | Camera running, face present | Camera running, no face | Camera unavailable |
/// | --- | --- | --- | --- |
/// | `strict` (default) | allowed | rejected | rejected |
/// | `voiceOnlyWhenCameraOff` | allowed | rejected | safe commands only |
/// | `voiceOnly` | allowed | allowed | allowed |
///
/// "Face present" means every presence reading checked across the utterance, from
/// `lead` seconds before it began to `lag` seconds after it ended, is present with at
/// least `minimumConfidence` and no older than `maximumAge` at the time it is checked.
/// The voice match is always required as well; presence never replaces it.
public struct PresencePolicy: Equatable, Sendable {
    public enum Mode: String, Codable, Sendable {
        case strict
        case voiceOnlyWhenCameraOff
        case voiceOnly
    }

    public var mode: Mode = .strict
    public var minimumConfidence = 0.6
    /// The camera runs slower than audio and lags it; a reading this old still counts.
    public var maximumAge = 0.5
    public var lead = 0.25
    public var lag = 0.3
    /// Spacing of the checks across the utterance.
    public var step = 0.25

    public init(mode: Mode = .strict) { self.mode = mode }
}

public enum PresenceDecision: Equatable, Sendable {
    case present
    case absent(at: Double)
    case cameraUnavailable
    /// The policy does not ask for presence for this command.
    case notRequired
}

public enum PresenceCheck {
    /// The presence part of the fusion for an utterance spanning `start`...`end`, evaluated at `now`.
    public static func evaluate(_ policy: PresencePolicy, provider: FacePresenceProviding?, camera: FaceCameraStatus,
                                start: Double, end: Double, now: Double, tier: RiskTier) -> PresenceDecision {
        switch policy.mode {
        case .voiceOnly: return .notRequired
        case .voiceOnlyWhenCameraOff where camera == .unavailable || provider == nil:
            return tier == .safe ? .notRequired : .cameraUnavailable
        default: break
        }
        guard camera == .running, let provider else { return .cameraUnavailable }
        var times: [Double] = []
        var t = start - policy.lead
        while t < end { times.append(t); t += policy.step }
        times.append(min(now, end + policy.lag))
        for time in times {
            let reading = provider.presence(at: time)
            guard reading.present, reading.confidence >= policy.minimumConfidence,
                  time - reading.timestamp <= policy.maximumAge, reading.timestamp <= time + 1e-6 else { return .absent(at: time) }
        }
        return .present
    }
}

/// A stand-in until the face tracker lands: it never sees anyone, and reports the camera as unavailable.
public final class NoFacePresence: FacePresenceProviding {
    public init() {}
    public func presence(at time: Double) -> FacePresence { .absent(at: time) }
}

/// How much harm a command can do, which decides who may give it and whether it needs a confirm gesture.
public enum RiskTier: Int, Comparable, Codable, Sendable, CaseIterable {
    /// Easy to undo and harmless if misheard: media, volume, scrolling, overviews.
    case safe
    /// Changes what is on screen or in a document but can be undone.
    case standard
    /// Can lose work or act on someone's behalf: needs the owner's confirm gesture.
    case risky

    public static func < (a: RiskTier, b: RiskTier) -> Bool { a.rawValue < b.rawValue }
}

/// The risk table. Every command an utterance can produce is listed here.
///
/// | Tier | Commands |
/// | --- | --- |
/// | safe | play/pause, next/previous track, volume up/down, mute, scroll, Mission Control, show desktop |
/// | standard | open/switch/hide app, new tab/window, minimize, full screen, undo/redo, copy/paste/select all, save, click, move window, zoom, rotate, send window to display, dismiss, switch Space, gesture-only commands |
/// | risky | close window, close tab, quit app, delete, send, gesture browser close, close tossed window, plugin commands (a plugin can do anything) |
public enum RiskTable {
    public static func tier(of command: Command) -> RiskTier {
        switch command {
        case .scroll, .missionControl: return .safe
        case .moveCursor, .click, .minimizeSelectedWindow, .grabWindow, .dragWindow, .releaseWindow, .clearSelection,
             .zoom, .rotate, .moveWindowToDisplay, .dismiss, .switchSpace: return .standard
        case .closeBrowserTab, .closeGrabbedWindow, .plugin: return .risky
        case .spoken(let spoken): return tier(of: spoken)
        }
    }

    public static func tier(of spoken: SpokenCommand) -> RiskTier {
        switch spoken {
        case .playPause, .nextTrack, .previousTrack, .volumeUp, .volumeDown, .mute, .showDesktop:
            return .safe
        case .openApp, .switchToApp, .hideApp, .newTab, .newWindow, .minimizeWindow, .toggleFullScreen, .undo, .redo, .copy, .paste,
             .selectAll, .save, .moveWindow:
            return .standard
        case .closeWindow, .closeTab, .quitApp, .delete, .send:
            return .risky
        }
    }
}

/// What a voice that is not the owner's may do while the owner has opened a guest session.
public struct GuestPolicy: Equatable, Sendable, Codable {
    /// The highest tier a guest may use. Guests never get risky commands, whatever this says.
    public var maximumTier: RiskTier = .safe
    /// Longest session the owner may grant, in seconds.
    public var maximumDuration: Double = 4 * 3600

    public init(maximumTier: RiskTier = .safe) { self.maximumTier = min(maximumTier, .standard) }

    public func allows(_ tier: RiskTier) -> Bool { tier <= min(maximumTier, .standard) }
}

/// An owner-granted window in which other voices may use guest commands.
public struct GuestSession: Equatable, Sendable, Codable {
    public var started: Double
    public var expires: Double

    public init(started: Double, duration: Double, policy: GuestPolicy) {
        self.started = started
        expires = started + max(0, min(duration, policy.maximumDuration))
    }

    public func isActive(at time: Double) -> Bool { time >= started && time < expires }
}

/// Who spoke, as far as the system can tell.
public enum Speaker: Equatable, Sendable {
    case owner(score: Double)
    case guest(score: Double)
    case unknown(score: Double?)
}

public enum Authorization: Equatable, Sendable {
    case allowed(needsConfirmation: Bool)
    case denied(DenialReason)
}

public enum DenialReason: Equatable, Sendable {
    case notOwner
    case noOwnerEnrolled
    case guestNotPermitted(RiskTier)
    case noFace
    case cameraUnavailable
    case ownerOnly
}

/// The single place that decides whether a routed command may run: speaker, guest session,
/// presence, and the confirm-gesture rule. Nothing reaches the executor without passing it,
/// including commands proposed by the optional language model.
public struct CommandAuthorizer: Sendable {
    public var presence: PresencePolicy
    public var guest: GuestPolicy
    /// Replay detector and lip sync; a suspected replay is denied as `.notOwner`, whoever it sounds like.
    public var liveness = LivenessPolicy()

    public init(presence: PresencePolicy = PresencePolicy(), guest: GuestPolicy = GuestPolicy()) {
        self.presence = presence; self.guest = guest
    }

    /// `authorize(tier:speaker:guestSession:presence:now:)` after the liveness check: audio that
    /// looks replayed, or a face in view whose lips do not move with it, never runs a command.
    public func authorize(tier: RiskTier, speaker: Speaker, guestSession: GuestSession?, presence decision: PresenceDecision,
                          liveness: LivenessDecision, now: Double) -> Authorization {
        if case .suspectedReplay = liveness { return .denied(.notOwner) }
        return authorize(tier: tier, speaker: speaker, guestSession: guestSession, presence: decision, now: now)
    }

    public func authorize(tier: RiskTier, speaker: Speaker, guestSession: GuestSession?, presence decision: PresenceDecision,
                          now: Double) -> Authorization {
        switch speaker {
        case .owner:
            break
        case .guest, .unknown:
            guard let session = guestSession, session.isActive(at: now) else { return .denied(.notOwner) }
            guard guest.allows(tier) else { return .denied(.guestNotPermitted(tier)) }
        }
        switch decision {
        case .present, .notRequired: break
        case .absent: return .denied(.noFace)
        case .cameraUnavailable: return .denied(.cameraUnavailable)
        }
        if case .owner = speaker { return .allowed(needsConfirmation: tier == .risky) }
        return .allowed(needsConfirmation: false)
    }

    public func authorizeMeta(speaker: Speaker, presence decision: PresenceDecision, liveness: LivenessDecision) -> Authorization {
        if case .suspectedReplay = liveness { return .denied(.ownerOnly) }
        return authorizeMeta(speaker: speaker, presence: decision)
    }

    /// Meta requests such as opening a guest session are the owner's alone, and also need presence.
    public func authorizeMeta(speaker: Speaker, presence decision: PresenceDecision) -> Authorization {
        guard case .owner = speaker else { return .denied(.ownerOnly) }
        switch decision {
        case .present, .notRequired: return .allowed(needsConfirmation: false)
        case .absent: return .denied(.noFace)
        case .cameraUnavailable: return .denied(.cameraUnavailable)
        }
    }
}
