import Foundation

enum TextCleanup {
    private static let fillers = "äh+|ähm+|öh+|öhm+|ehm+|hmm+|mhm+|uh+|uhm+|erm+"
    private static let stumble = #"(?i)(?<![\p{L}\p{N}])(?!(?:die|der|das|den|dem|des|sie|ihr|es|sehr|ganz|had|that|is|can|will)(?![\p{L}\p{N}]))(\p{L}+)(?:[ \t]+\1)+(?![\p{L}\p{N}])"#

    static func apply(_ input: String, language: DictationLanguage) -> String {
        let words = fillers + (language == .en ? "|um" : "")
        let pattern = #"(?<![\p{L}\p{N}])(?:"# + words + #")(?![\p{L}\p{N}])"#
        func replace(_ text: String, _ pattern: String, _ template: String) -> String {
            text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        // Handle a hesitation at the beginning of each sentence separately so its successor retains sentence case.
        let prefix = #"(?i)(^|[.!?]\s+)(?:"# + pattern + #"(?:[ \t]*[,;:])?[ \t]*)+(\p{L})"#
        let mutable = NSMutableString(string: input)
        let regex = try! NSRegularExpression(pattern: prefix)
        for m in regex.matches(in: input, range: NSRange(location: 0, length: mutable.length)).reversed() {
            mutable.replaceCharacters(in: m.range, with: mutable.substring(with: m.range(at: 1)) + mutable.substring(with: m.range(at: 2)).uppercased())
        }
        var text = replace(mutable as String, "(?i)" + pattern + #"(?:[ \t]*,)?"#, "")
        text = replace(text, stumble, "$1")
        guard text != input || text.trimmingCharacters(in: .whitespaces).hasPrefix(",") else { return text }
        text = replace(text, #"[ \t]+([,.!?:;])"#, "$1")
        text = replace(text, #",+(?=[.!?;:])"#, "")
        text = replace(text, #"[ \t]{2,}"#, " ")
        let orphanedComma = text.trimmingCharacters(in: .whitespaces).hasPrefix(",")
        text = replace(text, #"^[\s,;:]+"#, "")
        if orphanedComma, let first = text.first { text = first.uppercased() + text.dropFirst() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
