import Foundation

struct RenameTemplateValidationResult {
    let isValid: Bool
    let errorMessage: String?
    let warningMessage: String?
}

struct RenameTemplateValidator {
    private static let bracketTokenRegex = try! NSRegularExpression(pattern: #"\[[^\]]+\]"#)
    private static let knownTokens: Set<String> = ["[original]", "[s1]", "[s2]", "[s3]", "[s4]", "[s5]"]

    static func validate(_ template: String) -> RenameTemplateValidationResult {
        guard !template.isEmpty else {
            return invalid("The filename template is empty.")
        }
        let segments: [RenameTemplateParser.Segment]
        do {
            segments = try RenameTemplateParser.segments(of: template)
        } catch {
            return invalid(error.localizedDescription)
        }

        var combinedText = ""
        var patterns: [String] = []
        for segment in segments {
            let text: String
            switch segment {
            case .pattern(let value):
                text = value
                patterns.append(value)
            case .literal(let value):
                text = value
            }
            if text.contains("/") || text.contains(":") || text.contains("\0") || text.contains("\n") || text.contains("\r") {
                return invalid("Filenames cannot contain '/', ':', or line breaks.")
            }
            combinedText += text
        }

        if combinedText.trimmingCharacters(in: .whitespaces).isEmpty {
            return invalid("The filename template cannot be blank.")
        }
        if combinedText.hasPrefix(".") {
            return invalid("Filenames cannot start with '.' (hidden files).")
        }

        // Bracket-like strings inside quotes are ordinary text, not tokens.
        for pattern in patterns {
            let range = NSRange(pattern.startIndex..<pattern.endIndex, in: pattern)
            for match in bracketTokenRegex.matches(in: pattern, range: range) {
                guard let range = Range(match.range, in: pattern) else { continue }
                let token = String(pattern[range])
                guard knownTokens.contains(token) else {
                    return invalid("Unsupported token: \(token)")
                }
            }
        }
        let hasUniqueToken = patterns.contains { pattern in
            knownTokens.contains { pattern.contains($0) }
        }
        let warning = hasUniqueToken ? nil :
            "Filenames may conflict. Add a sequence token [s1]–[s5] or include [original]."
        return RenameTemplateValidationResult(isValid: true, errorMessage: nil, warningMessage: warning)
    }
    private static func invalid(_ message: String) -> RenameTemplateValidationResult {
        RenameTemplateValidationResult(isValid: false, errorMessage: message, warningMessage: nil)
    }
}
