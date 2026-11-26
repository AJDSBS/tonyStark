import Foundation
import Intent

extension GrammarRule {
    /// A rule that runs a plugin's command when its phrase is said. Plugin commands are risky (see `RiskTable`), so the owner
    /// confirms each one with the confirm gesture before it runs.
    public static func plugin(commandID: String, phrase: String) -> GrammarRule? {
        let words = Words.tokenize(phrase)
        guard !words.isEmpty else { return nil }
        return GrammarRule("plugin:" + commandID, [words.joined(separator: " ")]) { _ in .command(.fixed(.plugin(id: commandID, argument: nil))) }
    }
}
