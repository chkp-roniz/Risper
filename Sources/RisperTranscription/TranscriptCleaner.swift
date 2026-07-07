import Foundation

public enum TranscriptCleaner {
    private static let timestampPatterns = [
        #"\[[0-9:.]+\s*(?:-->|-)\s*[0-9:.]+\]"#,
        #"\([0-9:.]+\s*(?:-->|-)\s*[0-9:.]+\)"#,
        #"\[[0-9:.]+\]"#,
        #"\([0-9:.]+\)"#
    ]

    public static func clean(_ transcript: String) -> String {
        var cleaned = transcript

        for pattern in timestampPatterns {
            cleaned = cleaned.replacingOccurrences(
                of: pattern,
                with: " ",
                options: .regularExpression
            )
        }

        cleaned = cleaned.replacingOccurrences(
            of: #"\s+"#,
            with: " ",
            options: .regularExpression
        )

        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns true if `text` contains any character in the Hebrew Unicode
    /// block (U+0590-U+05FF). Used to catch the Ivrit.ai Hebrew model
    /// emitting Hebrew script even when a non-Hebrew language was forced.
    public static func containsHebrew(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x0590...0x05FF).contains(scalar.value)
        }
    }
}
