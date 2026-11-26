import Foundation

/// Word-level text helpers shared by the keyword matcher and the command grammar.
public enum Words {
    /// Lowercase words with punctuation removed. "Full-screen," becomes ["full", "screen"].
    public static func tokenize(_ text: String) -> [String] {
        let lowered = text.lowercased().replacingOccurrences(of: "’", with: "'")
        var words: [String] = []
        var current = ""
        for ch in lowered {
            if ch.isLetter || ch.isNumber { current.append(ch) }
            else if ch == "'" { continue }
            else if !current.isEmpty { words.append(current); current = "" }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    public static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var previous = Array(0...y.count), current = previous
        for i in 1...x.count {
            current[0] = i
            for j in 1...y.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return previous[y.count]
    }

    /// A rough English sound key: spelling variants that sound alike ("clothes"/"close",
    /// "safary"/"safari") get the same or a nearby key.
    public static func soundKey(_ word: String) -> String {
        var s = word.lowercased()
        for (from, to) in [("ph", "f"), ("ck", "k"), ("qu", "kw"), ("x", "ks"), ("th", "t"), ("dg", "j"), ("sh", "s"), ("ch", "c"),
                           ("ce", "se"), ("ci", "si"), ("cy", "sy"), ("wh", "w"), ("gh", ""), ("kn", "n"), ("wr", "r")] {
            s = s.replacingOccurrences(of: from, with: to)
        }
        s = s.replacingOccurrences(of: "c", with: "k").replacingOccurrences(of: "z", with: "s").replacingOccurrences(of: "q", with: "k")
        guard let first = s.first else { return "" }
        var key = String(first)
        for ch in s.dropFirst() where !"aeiouyh".contains(ch) && key.last != ch { key.append(ch) }
        if key.count > 2, key.hasSuffix("s") { key.removeLast() }
        return key
    }

    /// 0 for the same word, rising towards 1 as spelling and sound diverge; nil when too far apart to be an ASR slip.
    public static func mismatch(_ heard: String, _ expected: String) -> Double? {
        if heard == expected { return 0 }
        let longest = max(heard.count, expected.count)
        guard min(heard.count, expected.count) >= 3 else { return nil }
        let spelling = editDistance(heard, expected)
        let allowed = longest >= 8 ? 2 : (longest >= 4 ? 1 : 0)
        if spelling <= allowed { return 0.15 * Double(spelling) }
        let a = soundKey(heard), b = soundKey(expected)
        if a == b, a.count >= 2 { return 0.2 }
        if a.count >= 3, b.count >= 3, editDistance(a, b) == 1, heard.first == expected.first { return 0.3 }
        return nil
    }

    private static let units = ["zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
                                "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
                                "seventeen": 17, "eighteen": 18, "nineteen": 19]
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60]

    /// Replaces number words with digits: "twenty five" → "25", "a couple of" → "2", "a few" → "3", "once" → "1", "twice" → "2".
    public static func normalizeNumbers(_ words: [String]) -> [(word: String, source: Int)] {
        var out: [(String, Int)] = []
        var i = 0
        while i < words.count {
            let w = words[i]
            if w == "a", i + 1 < words.count, words[i + 1] == "couple" {
                out.append(("2", i)); i += 2
                if i < words.count, words[i] == "of" { i += 1 }
                continue
            }
            if w == "a", i + 1 < words.count, words[i + 1] == "few" { out.append(("3", i)); i += 2; continue }
            if w == "once" { out.append(("1", i)); i += 1; continue }
            if w == "twice" { out.append(("2", i)); i += 1; continue }
            if let t = tens[w] {
                if i + 1 < words.count, let u = units[words[i + 1]], u < 10, u > 0 { out.append((String(t + u), i)); i += 2 } else { out.append((String(t), i)); i += 1 }
                continue
            }
            if let u = units[w] { out.append((String(u), i)); i += 1; continue }
            out.append((w, i)); i += 1
        }
        return out
    }
}
