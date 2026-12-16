import Foundation

enum NumberingClipboardPolicy {
    private static let labeled = try! NSRegularExpression(
        pattern: #"(?:운송장|송장)\s*번호\s*[:：]?\s*([0-9]+)"#
    )
    private static let standalone = try! NSRegularExpression(pattern: #"^[0-9]{8,18}$"#)

    // Automatic paste still requires at least 10 digits. Manual entry supports
    // shorter numbers, but both paths must agree on the actual waybill.
    static func extract(_ raw: String) -> String {
        let number = manual(raw)
        return number.count >= 10 ? number : ""
    }

    static func manual(_ raw: String) -> String {
        guard !raw.isEmpty, raw.count <= 3000 else { return "" }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        if standalone.firstMatch(in: text, range: range) != nil { return text }
        let numbers = Set(labeled.matches(in: text, range: range).compactMap { match -> String? in
            guard let number = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[number])
        })
        guard numbers.count == 1, let number = numbers.first, (8...18).contains(number.count) else { return "" }
        return number
    }
}
