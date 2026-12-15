import Foundation
import Intent

/// What a routed utterance asks for. Deictic forms carry the index of the word ("this",
/// "there") whose moment decides where the user was pointing.
public enum CommandTemplate: Equatable {
    case fixed(Command)
    case closeWindowAtPointer(word: Int)
    case minimizeWindowAtPointer(word: Int)
    case clickAtPointer(word: Int)
    /// Scroll at wherever the pointer is when the utterance ends; pixels, positive scrolls up.
    case scrollAtPointer(pixels: Int32)
    /// Zoom about wherever the pointer is when the utterance ends; multiplicative, 1.1 grows by a step.
    case zoomAtPointer(factor: Double)
    /// Rotate about wherever the pointer is when the utterance ends; counter-clockwise positive.
    case rotateAtPointer(radians: Double)
    case moveWindow(fromWord: Int, toWord: Int)
}

/// Requests about the voice system itself rather than the computer.
public enum MetaIntent: Equatable, Sendable {
    case cancel
    /// Lets other voices use guest-permitted commands for this many seconds.
    case startGuestSession(seconds: Double)
    case endGuestSession
    /// Voice asks the control surface to pause hand-driven computer control; voice keeps listening.
    case pauseGestures
    /// Voice asks the control surface to validate and resume hand-driven computer control.
    case resumeGestures
    /// Voice asks for the unified gesture and voice help on screen.
    case showHelp
}

public enum RouteResult: Equatable {
    case command(CommandTemplate, confidence: Double, rule: String)
    case meta(MetaIntent, confidence: Double)
    /// Two readings were too close to choose; ask instead of guessing. The strings name the choices.
    case ambiguous([String])
    case unrecognized
}

/// One row of the grammar: an id, the phrasings that express it, and how to build its command.
public struct GrammarRule {
    public let id: String
    public let patterns: [String]
    let build: (GrammarMatch) -> RouteOutcome?

    init(_ id: String, _ patterns: [String], _ build: @escaping (GrammarMatch) -> RouteOutcome?) {
        self.id = id; self.patterns = patterns; self.build = build
    }
}

enum RouteOutcome {
    case command(CommandTemplate)
    case meta(MetaIntent)
}

/// Slots captured while matching one pattern.
public struct GrammarMatch {
    public var app: String?
    public var number: Int?
    public var direction: Int?
    /// Word indices of deictic words, in order.
    public var deictics: [Int] = []
    /// The pattern words that matched, for rules that read a modifier such as "bit" or "hours".
    public var words: [String] = []
}

/// Turns a transcript into a command with a table of rules, synonyms and slots, tolerant of
/// filler words and small recognition slips. Every reading is scored; if the two best
/// readings name different commands and score within `ambiguityMargin`, the router asks.
/// Words outside the rule are tolerated only as fillers, plus one unknown word in the middle;
/// an utterance that starts or ends with something the rule does not say is not a command.
///
/// Pattern syntax, one word per space-separated element:
/// `a|b` one of the words, `[a|b]` optionally one of them, `{app}` an app name (one to
/// three words), `{n}` a number, `{dir}` up or down, `{this}` a deictic word
/// (this, that, it, here, there), `[{n}]` / `[{this}]` optional slots.
public struct CommandGrammar {
    public var appNames: [String]
    public var minimumConfidence = 0.62
    public var ambiguityMargin = 0.08
    public let rules: [GrammarRule]
    private let compiled: [(rule: Int, elements: [Element])]
    private let cache = SlipCache()

    /// Word-similarity results, which are pure and reused across routes.
    final class SlipCache: @unchecked Sendable {
        private let lock = NSLock()
        private var slips: [String: Double?] = [:]
        private var apps: [String: (String, Double)?] = [:]

        func slip(_ heard: String, _ expected: String) -> Double? {
            let key = heard + "|" + expected
            lock.lock(); defer { lock.unlock() }
            if let cached = slips[key] { return cached }
            let value = Words.mismatch(heard, expected)
            if slips.count > 50_000 { slips.removeAll() }
            slips[key] = value
            return value
        }

        func app(_ heard: String, _ compute: (String) -> (String, Double)?) -> (String, Double)? {
            lock.lock(); defer { lock.unlock() }
            if let cached = apps[heard] { return cached }
            let value = compute(heard)
            if apps.count > 20_000 { apps.removeAll() }
            apps[heard] = value
            return value
        }
    }

    public static let defaultApps = [
        "Safari", "Mail", "Finder", "Music", "Spotify", "Notes", "Calendar", "Messages", "Slack", "Google Chrome", "Chrome",
        "Firefox", "Terminal", "System Settings", "Photos", "Maps", "Xcode", "Visual Studio Code", "Zoom", "FaceTime",
        "Preview", "TextEdit", "Pages", "Numbers", "Keynote", "Reminders", "App Store", "Activity Monitor", "Podcasts",
        "Discord", "WhatsApp", "Microsoft Word", "Microsoft Excel", "Microsoft Teams", "Arc", "Brave Browser", "Contacts"
    ]

    /// Words skipped at no meaning cost wherever they appear.
    static let fillers: Set<String> = [
        "please", "um", "uh", "er", "erm", "hmm", "just", "could", "can", "would", "will", "you", "jarvis", "hey", "okay", "ok",
        "now", "for", "me", "and", "i", "want", "wanna", "to", "id", "like", "kindly", "quickly", "right", "the", "a", "an",
        "so", "well", "go", "ahead", "do", "maybe", "actually", "real", "quick", "thanks", "thank", "oh", "yeah", "hi", "yo"
    ]

    /// `extraRules` come after the built-in table; the app adds one per plugin phrase.
    public init(appNames: [String] = CommandGrammar.defaultApps, extraRules: [GrammarRule] = []) {
        self.appNames = appNames
        rules = Self.table + extraRules
        compiled = rules.enumerated().flatMap { index, rule in rule.patterns.map { (index, Self.compile($0)) } }
    }

    /// Routes `text`. Word indices in deictic templates refer to `Words.tokenize(text)`.
    public func route(_ text: String) -> RouteResult {
        let raw = Words.tokenize(text)
        let tokens = Words.normalizeNumbers(raw).map { Token(word: $0.word, source: $0.source) }
        guard !tokens.isEmpty else { return .unrecognized }
        let matcher = Matcher(grammar: self, tokens: tokens)
        var readings: [(score: Double, rule: Int, outcome: RouteOutcome)] = []
        for (ruleIndex, elements) in compiled {
            guard let (cost, match) = matcher.best(elements), cost <= 1 - minimumConfidence,
                  let outcome = rules[ruleIndex].build(match) else { continue }
            readings.append((1 - cost, ruleIndex, outcome))
        }
        readings.sort { $0.score > $1.score }
        guard let top = readings.first else { return .unrecognized }
        if let rival = readings.dropFirst().first(where: { rules[$0.rule].id != rules[top.rule].id }),
           top.score - rival.score < ambiguityMargin {
            return .ambiguous([Self.describe(rules[top.rule].id), Self.describe(rules[rival.rule].id)])
        }
        switch top.outcome {
        case .command(let template): return .command(template, confidence: top.score, rule: rules[top.rule].id)
        case .meta(let meta): return .meta(meta, confidence: top.score)
        }
    }

    /// True when more words could still change what `text` means: some phrasing in the grammar
    /// starts with these words and continues with a required word, a number, an app name, a
    /// deictic word, or an amount ("a bit", "five times"). "Scroll down" and "close this" can be
    /// extended; "pause the music" cannot. The pipeline waits for a longer pause before acting on
    /// an utterance that can be extended.
    public func canExtend(_ text: String) -> Bool {
        let tokens = Words.normalizeNumbers(Words.tokenize(text)).map { Token(word: $0.word, source: $0.source) }
        guard !tokens.isEmpty else { return true }
        let matcher = Matcher(grammar: self, tokens: tokens)
        return compiled.contains { matcher.extends($0.elements) }
    }

    /// How much silence a transcript needs before it is acted on: none of its phrasings can
    /// continue (`terminal`, "mute"), it is a command more words could still modify
    /// (`extendable`, "scroll down" … "a bit"), or it is not a command yet (`incomplete`, "open").
    public enum Completion: Equatable, Sendable {
        case terminal
        case extendable
        case incomplete
    }

    public func completion(_ text: String) -> Completion {
        switch route(text) {
        case .command, .meta: return canExtend(text) ? .extendable : .terminal
        case .ambiguous, .unrecognized: return .incomplete
        }
    }

    static let amountWords: Set<String> = ["bit", "little", "lot", "by", "minutes", "minute", "hours", "hour"]

    // MARK: Matching

    struct Token { let word: String; let source: Int }

    enum Element {
        case words(Set<String>, optional: Bool)
        case app(optional: Bool)
        case number(optional: Bool)
        case direction
        case deictic(optional: Bool)
    }

    static func compile(_ pattern: String) -> [Element] {
        pattern.split(separator: " ").map { part in
            var text = String(part)
            let optional = text.hasPrefix("[") && text.hasSuffix("]")
            if optional { text = String(text.dropFirst().dropLast()) }
            switch text {
            case "{app}": return .app(optional: optional)
            case "{n}": return .number(optional: optional)
            case "{dir}": return .direction
            case "{this}": return .deictic(optional: optional)
            default: return .words(Set(text.split(separator: "|").map(String.init)), optional: optional)
            }
        }
    }

    static let fillerCost = 0.01
    static let unknownCost = 0.3
    static let deicticWords: Set<String> = ["this", "that", "it", "here", "there"]
    static let directions: [String: Int] = ["up": 1, "upward": 1, "upwards": 1, "down": -1, "downward": -1, "downwards": -1]

    /// Finds the cheapest way for a pattern to consume every token: pattern words (exact or a
    /// small recognition slip), fillers anywhere, and at most one unknown word, which must sit between words of the pattern.
    /// Results are memoised per (element, token, unknowns) so each route stays well under a millisecond.
    final class Matcher {
        let grammar: CommandGrammar
        let tokens: [Token]
        private var memo: [Int: (Double, GrammarMatch)?] = [:]
        private var elements: [Element] = []

        init(grammar: CommandGrammar, tokens: [Token]) { self.grammar = grammar; self.tokens = tokens }

        func best(_ elements: [Element]) -> (Double, GrammarMatch)? {
            self.elements = elements
            memo.removeAll(keepingCapacity: true)
            return suffix(0, 0, 0)
        }

        private var prefixMemo: [Int: Bool] = [:]

        func extends(_ elements: [Element]) -> Bool {
            self.elements = elements
            prefixMemo.removeAll(keepingCapacity: true)
            return prefix(0, 0)
        }

        private func changesMeaning(_ element: Element) -> Bool {
            switch element {
            case .words(let options, let optional): return !optional || !options.isDisjoint(with: CommandGrammar.amountWords)
            case .app, .number, .direction, .deictic: return true
            }
        }

        private func prefix(_ e: Int, _ t: Int) -> Bool {
            let key = e * 64 + t
            if let cached = prefixMemo[key] { return cached }
            var result = false
            if t == tokens.count || tokens[t...].allSatisfy({ CommandGrammar.fillers.contains($0.word) }) {
                result = e < elements.count && elements[e...].contains(where: changesMeaning)
            }
            if !result, t < tokens.count, e < elements.count {
                if CommandGrammar.fillers.contains(tokens[t].word), prefix(e, t + 1) { result = true }
                if !result {
                    switch elements[e] {
                    case .words(let options, let optional):
                        if optional, prefix(e + 1, t) { result = true }
                        else if options.contains(where: { slip(tokens[t].word, $0) != nil }) { result = prefix(e + 1, t + 1) }
                    case .app(let optional):
                        if optional, prefix(e + 1, t) { result = true }
                        else { result = (1...3).contains { t + $0 <= tokens.count && app(tokens[t..<t + $0].map(\.word).joined(separator: " ")) != nil && prefix(e + 1, t + $0) } }
                    case .number(let optional):
                        if optional, prefix(e + 1, t) { result = true }
                        else if Int(tokens[t].word) != nil { result = prefix(e + 1, t + 1) }
                    case .direction:
                        if CommandGrammar.directions[tokens[t].word] != nil { result = prefix(e + 1, t + 1) }
                    case .deictic(let optional):
                        if optional, prefix(e + 1, t) { result = true }
                        else if CommandGrammar.deicticWords.contains(tokens[t].word) { result = prefix(e + 1, t + 1) }
                    }
                }
            }
            prefixMemo[key] = result
            return result
        }

        private func slip(_ heard: String, _ expected: String) -> Double? { grammar.cache.slip(heard, expected) }

        private func app(_ heard: String) -> (String, Double)? { grammar.cache.app(heard, grammar.matchApp) }

        private func suffix(_ e: Int, _ t: Int, _ unknown: Int) -> (Double, GrammarMatch)? {
            let key = (e * 64 + t) * 4 + unknown
            if let cached = memo[key] { return cached }
            let value = compute(e, t, unknown)
            memo[key] = value
            return value
        }

        private func compute(_ e: Int, _ t: Int, _ unknown: Int) -> (Double, GrammarMatch)? {
            if e == elements.count {
                guard unknown != 1, tokens[t...].allSatisfy({ CommandGrammar.fillers.contains($0.word) }) else { return nil }
                return (Double(tokens.count - t) * CommandGrammar.fillerCost, GrammarMatch())
            }
            var best: (Double, GrammarMatch)?
            func consider(_ result: (Double, GrammarMatch)?, plus cost: Double, _ update: (inout GrammarMatch) -> Void = { _ in }) {
                guard var result else { return }
                result.0 += cost
                update(&result.1)
                if best == nil || result.0 < best!.0 { best = result }
            }
            if t < tokens.count {
                if CommandGrammar.fillers.contains(tokens[t].word) { consider(suffix(e, t + 1, unknown), plus: CommandGrammar.fillerCost) }
                else if unknown == 0, t > 0, e > 0 { consider(suffix(e, t + 1, 1), plus: CommandGrammar.unknownCost) }
            }
            let used = unknown == 1 ? 2 : unknown
            switch elements[e] {
            case .words(let options, let optional):
                if optional { consider(suffix(e + 1, t, unknown), plus: 0) }
                if t < tokens.count {
                    var found: (String, Double)?
                    for option in options { if let cost = slip(tokens[t].word, option), found == nil || cost < found!.1 { found = (option, cost) } }
                    if let (word, cost) = found { consider(suffix(e + 1, t + 1, used), plus: cost) { $0.words.insert(word, at: 0) } }
                }
            case .app(let optional):
                if optional { consider(suffix(e + 1, t, unknown), plus: 0) }
                for length in 1...3 where t + length <= tokens.count {
                    guard let (name, cost) = app(tokens[t..<t + length].map(\.word).joined(separator: " ")) else { continue }
                    consider(suffix(e + 1, t + length, used), plus: cost) { $0.app = name }
                }
            case .number(let optional):
                if optional { consider(suffix(e + 1, t, unknown), plus: 0) }
                if t < tokens.count, let n = Int(tokens[t].word) { consider(suffix(e + 1, t + 1, used), plus: 0) { $0.number = n } }
            case .direction:
                if t < tokens.count, let d = CommandGrammar.directions[tokens[t].word] { consider(suffix(e + 1, t + 1, used), plus: 0) { $0.direction = d } }
            case .deictic(let optional):
                if optional { consider(suffix(e + 1, t, unknown), plus: 0) }
                if t < tokens.count, CommandGrammar.deicticWords.contains(tokens[t].word) {
                    let source = tokens[t].source
                    consider(suffix(e + 1, t + 1, used), plus: 0) { $0.deictics.insert(source, at: 0) }
                }
            }
            return best
        }
    }

    func matchApp(_ heard: String) -> (String, Double)? {
        var best: (String, Double)?
        for name in appNames {
            let wanted = name.lowercased()
            let cost: Double
            if heard == wanted { cost = 0 }
            else if heard.replacingOccurrences(of: " ", with: "") == wanted.replacingOccurrences(of: " ", with: "") { cost = 0.05 }
            else {
                let distance = Words.editDistance(heard, wanted)
                guard wanted.count >= 5, distance <= (wanted.count >= 9 ? 2 : 1) else {
                    if !wanted.contains(" "), !heard.contains(" "), let m = Words.mismatch(heard, wanted), m > 0 { if best == nil || m < best!.1 { best = (name, m) } }
                    continue
                }
                cost = 0.15 * Double(distance)
            }
            if best == nil || cost < best!.1 { best = (name, cost) }
        }
        return best
    }

    static func describe(_ id: String) -> String { ruleDescriptions[id] ?? id }

    // MARK: The grammar

    static let ruleDescriptions: [String: String] = [
        "closeWindow": "close the window", "closeTab": "close the tab", "quitApp": "quit the app", "minimize": "minimize the window",
        "hideApp": "hide the app", "volumeUp": "turn the volume up", "volumeDown": "turn the volume down", "scroll": "scroll",
        "nextTrack": "play the next track", "previousTrack": "play the previous track", "playPause": "play or pause",
        "openApp": "open an app", "switchApp": "switch apps", "moveWindow": "move a window", "click": "click"
    ]

    private static func spoken(_ command: SpokenCommand) -> RouteOutcome { .command(.fixed(.spoken(command))) }

    private static func steps(_ m: GrammarMatch) -> Int {
        max(1, min(m.number ?? (m.words.contains("bit") || m.words.contains("little") ? 1 : 2), 16))
    }

    /// The full table. Review it top to bottom: each row is one thing Jarvis can do.
    static let table: [GrammarRule] = [
        GrammarRule("closeWindow", ["close|shut [current|active|front] window", "close|shut {this} window", "close|shut {this}"]) { m in
            m.deictics.isEmpty ? spoken(.closeWindow(at: nil)) : .command(.closeWindowAtPointer(word: m.deictics[0]))
        },
        GrammarRule("closeTab", ["close|shut [this|that] [current] tab", "get rid of [this|that] tab"]) { _ in spoken(.closeTab) },
        GrammarRule("newTab", ["[open] new tab", "open tab"]) { _ in spoken(.newTab) },
        GrammarRule("newWindow", ["[open] new window"]) { _ in spoken(.newWindow) },
        GrammarRule("minimize", ["minimize [current|active] [window]", "minimize {this} [window]", "minimize|shrink {this} window"]) { m in
            m.deictics.isEmpty ? spoken(.minimizeWindow(at: nil)) : .command(.minimizeWindowAtPointer(word: m.deictics[0]))
        },
        GrammarRule("fullScreen", ["[make] [this|that|it] [window] full screen", "go|enter|exit|leave|toggle full screen", "full screen [mode]"]) { _ in spoken(.toggleFullScreen) },
        GrammarRule("hideApp", ["hide [this|that|it] [app|application|window]"]) { _ in spoken(.hideApp) },
        GrammarRule("showDesktop", ["show [me] desktop", "go to desktop", "clear screen"]) { _ in spoken(.showDesktop) },
        GrammarRule("missionControl", ["[show|open] mission control", "show [me] all windows"]) { _ in .command(.fixed(.missionControl)) },
        GrammarRule("quitApp", ["quit|exit {app}", "close {app} app|application", "close|shut {app}", "quit|exit [{this}] [app|application|program]"]) { m in
            spoken(.quitApp(m.app))
        },
        GrammarRule("openApp", ["open|launch|start|run [up] {app} [app|application]", "bring|fire up {app} [app|application]"]) { m in m.app.map { spoken(.openApp($0)) } },
        GrammarRule("switchApp", ["switch|change to {app} [app|application]", "go|jump to {app} [app|application]", "show [me] {app} [app|application]", "back to {app}"]) { m in m.app.map { spoken(.switchToApp($0)) } },
        GrammarRule("playPause", ["play|resume [music|song|video|playback|it]", "pause [music|song|video|playback|it]", "stop music|song|video|playback",
                                  "unpause [music|it]"]) { _ in spoken(.playPause) },
        GrammarRule("nextTrack", ["next [song|track|one]", "skip [this|that|it] [song|track|one]", "play next [song|track|one]"]) { _ in spoken(.nextTrack) },
        GrammarRule("previousTrack", ["previous|last song|track", "previous", "go to previous [song|track]", "play previous [song|track]",
                                      "go back [a|one] song|track"]) { _ in spoken(.previousTrack) },
        GrammarRule("volumeUp", ["turn|crank [volume|it|sound|music] up [bit|little]", "turn|crank [volume|it|sound|music] up {n}", "volume up [bit|little]", "volume up {n}",
                                 "raise|increase [volume|sound] [bit|little]", "raise|increase [volume|sound] [by] {n}", "louder", "make it louder",
                                 "turn up [volume|sound|music] [bit|little]", "turn up [volume|sound|music] {n}"]) { m in spoken(.volumeUp(steps: steps(m))) },
        GrammarRule("volumeDown", ["turn [volume|it|sound|music] down [bit|little]", "turn [volume|it|sound|music] down {n}", "volume down [bit|little]", "volume down {n}",
                                   "lower|decrease|reduce [volume|sound] [bit|little]", "lower|decrease|reduce [volume|sound] [by] {n}", "quieter", "make it quieter",
                                   "turn down [volume|sound|music] [bit|little]", "turn down [volume|sound|music] {n}"]) { m in spoken(.volumeDown(steps: steps(m))) },
        GrammarRule("mute", ["mute|unmute [sound|audio|volume|it|music]", "silence [sound|audio|it]"]) { _ in spoken(.mute) },
        GrammarRule("scroll", ["scroll|page {dir} [bit|little|lot]", "go {dir} [the] page", "scroll|page {dir} [by] {n} [times|pages|steps]"]) { m in
            let unit: Int32 = 240
            let count = m.number ?? (m.words.contains("lot") ? 4 : 1)
            let amount = Int32(max(1, min(count, 20))) * (m.words.contains("bit") || m.words.contains("little") ? unit / 2 : unit)
            return .command(.scrollAtPointer(pixels: Int32(m.direction ?? -1) * amount))
        },
        GrammarRule("undo", ["undo [this|that|it]", "undo last [thing|change]"]) { _ in spoken(.undo) },
        GrammarRule("redo", ["redo [this|that|it]"]) { _ in spoken(.redo) },
        GrammarRule("copy", ["copy [this|that|it|selection]"]) { _ in spoken(.copy) },
        GrammarRule("paste", ["paste [this|that|it] [here|there]"]) { _ in spoken(.paste) },
        GrammarRule("selectAll", ["select all|everything"]) { _ in spoken(.selectAll) },
        GrammarRule("save", ["save [this|that|it] [file|document|work]", "save changes"]) { _ in spoken(.save) },
        GrammarRule("delete", ["delete [this|that|it] [file|selection|item]", "trash [this|that|it]", "move this|that|it to trash"]) { _ in spoken(.delete) },
        GrammarRule("send", ["send [this|that|it] [message|email|mail|reply]"]) { _ in spoken(.send) },
        GrammarRule("click", ["click [on] [{this}]", "click on {this}"]) { m in .command(.clickAtPointer(word: m.deictics.first ?? -1)) },
        GrammarRule("moveWindow", ["put|move|drag [window] {this} [window] [over] {this}", "move {this} window [over] {this}"]) { m in
            m.deictics.count == 2 ? .command(.moveWindow(fromWord: m.deictics[0], toWord: m.deictics[1])) : nil
        },
        GrammarRule("dismiss", ["dismiss [this|that|it]", "escape", "close [this|that] menu", "close [this|that] dialog"]) { _ in .command(.fixed(.dismiss)) },
        GrammarRule("nextSpace", ["next space", "go to next space", "move to next space", "space right", "swipe space right"]) { _ in .command(.fixed(.switchSpace(.right))) },
        GrammarRule("previousSpace", ["previous space", "last space", "go to previous space", "move to previous space", "space left", "swipe space left"]) { _ in .command(.fixed(.switchSpace(.left))) },
        GrammarRule("zoomIn", ["zoom in [bit|little]", "zoom in on {this}", "make it bigger"]) { _ in .command(.zoomAtPointer(factor: 1.1)) },
        GrammarRule("zoomOut", ["zoom out [bit|little]", "zoom out of {this}", "make it smaller"]) { _ in .command(.zoomAtPointer(factor: 1 / 1.1)) },
        GrammarRule("rotateLeft", ["rotate left", "rotate counter clockwise", "rotate counterclockwise", "turn image left"]) { _ in .command(.rotateAtPointer(radians: 0.5)) },
        GrammarRule("rotateRight", ["rotate right", "rotate clockwise", "turn image right"]) { _ in .command(.rotateAtPointer(radians: -0.5)) },
        GrammarRule("pauseGestures", ["pause|stop|suspend gestures", "pause|stop|suspend hand control", "turn gestures off", "turn hand control off", "hands off"]) { _ in .meta(.pauseGestures) },
        GrammarRule("resumeGestures", ["resume|start|enable gestures", "resume|start|enable hand control", "turn gestures on", "turn hand control on", "hands on"]) { _ in .meta(.resumeGestures) },
        GrammarRule("showHelp", ["show|open [the] help", "show [me] commands", "show gesture help", "show voice help", "what can i say", "what are my commands", "help"]) { _ in .meta(.showHelp) },
        GrammarRule("cancel", ["cancel [this|that|it]", "never mind", "nevermind", "forget [about] it", "stop", "abort", "no"]) { _ in .meta(.cancel) },
        GrammarRule("startGuest", ["start|enable|begin|open guest mode|session [{n}] [minutes|minute|hours|hour]",
                                   "turn on guest mode|session [{n}] [minutes|minute|hours|hour]", "let guests in [{n}] [minutes|minute|hours|hour]"]) { m in
            let hours = m.words.contains("hours") || m.words.contains("hour")
            return .meta(.startGuestSession(seconds: Double(max(1, min(m.number ?? (hours ? 1 : 30), hours ? 4 : 240))) * (hours ? 3600 : 60)))
        },
        GrammarRule("endGuest", ["end|stop|close|exit guest mode|session", "turn off guest mode|session"]) { _ in .meta(.endGuestSession) }
    ]
}
