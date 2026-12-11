import Foundation

public struct MarkdownCheckboxMatch: Equatable, Sendable {
    public let index: Int
    public let lineIndex: Int
    public let isChecked: Bool
}

public enum MarkdownCheckboxHelper {
    private static let taskLineRegex = try! NSRegularExpression(
        pattern: #"^(\s*[-*+]\s+\[)([ xX])(\])(?:\s|$)"#,
        options: []
    )
    private static let fenceRegex = try! NSRegularExpression(
        pattern: #"^\s*(`{3,}|~{3,})(.*)$"#,
        options: []
    )

    public static func findCheckboxes(in markdown: String) -> [MarkdownCheckboxMatch] {
        let lines = markdown.components(separatedBy: "\n")
        var matches: [MarkdownCheckboxMatch] = []
        var activeFenceChar: Character?
        var activeFenceLength: Int = 0

        for (lineIdx, line) in lines.enumerated() {
            if let fence = detectFence(in: line, isClosing: activeFenceChar != nil) {
                if activeFenceChar == nil {
                    activeFenceChar = fence.char
                    activeFenceLength = fence.length
                    continue
                } else if activeFenceChar == fence.char && fence.length >= activeFenceLength {
                    activeFenceChar = nil
                    activeFenceLength = 0
                    continue
                }
            }
            if activeFenceChar != nil { continue }

            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)
            if let m = taskLineRegex.firstMatch(in: line, options: [], range: range) {
                let stateChar = nsLine.substring(with: m.range(at: 2))
                let checked = (stateChar == "x" || stateChar == "X")
                matches.append(MarkdownCheckboxMatch(index: matches.count, lineIndex: lineIdx, isChecked: checked))
            }
        }
        return matches
    }

    public static func toggleCheckbox(at targetIndex: Int, in markdown: String) -> String {
        var lines = markdown.components(separatedBy: "\n")
        var activeFenceChar: Character?
        var activeFenceLength: Int = 0
        var seenCount = 0

        for lineIdx in lines.indices {
            let line = lines[lineIdx]
            if let fence = detectFence(in: line, isClosing: activeFenceChar != nil) {
                if activeFenceChar == nil {
                    activeFenceChar = fence.char
                    activeFenceLength = fence.length
                    continue
                } else if activeFenceChar == fence.char && fence.length >= activeFenceLength {
                    activeFenceChar = nil
                    activeFenceLength = 0
                    continue
                }
            }
            if activeFenceChar != nil { continue }

            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)
            if let m = taskLineRegex.firstMatch(in: line, options: [], range: range) {
                if seenCount == targetIndex {
                    let stateRange = m.range(at: 2)
                    let current = nsLine.substring(with: stateRange)
                    let replacement = (current == "x" || current == "X") ? " " : "x"
                    lines[lineIdx] = nsLine.replacingCharacters(in: stateRange, with: replacement)
                    return lines.joined(separator: "\n")
                }
                seenCount += 1
            }
        }
        return markdown
    }

    private static func detectFence(in line: String, isClosing: Bool) -> (char: Character, length: Int)? {
        let nsLine = line as NSString
        let range = NSRange(location: 0, length: nsLine.length)
        guard let m = fenceRegex.firstMatch(in: line, options: [], range: range) else { return nil }
        let fenceStr = nsLine.substring(with: m.range(at: 1))
        let rest = nsLine.substring(with: m.range(at: 2))
        guard let first = fenceStr.first else { return nil }
        if isClosing {
            guard rest.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        } else if first == "`" {
            // CommonMark: info string for backtick fence cannot contain backticks (excludes ```inline```)
            guard !rest.contains("`") else { return nil }
        }
        return (first, fenceStr.count)
    }
}
