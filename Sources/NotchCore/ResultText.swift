import CryptoKit
import Foundation

public enum ResultText {
    /// A short extract of the agent's final answer. Preserve the agent's wording and order.
    public static func excerpt(_ message: String?) -> String? {
        guard let message else { return nil }
        let limit = 900
        var lines = [String]()
        let sample = String(decoding: message.utf8.prefix(16_384), as: UTF8.self)
        for raw in sample.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("```") { continue }
            line = line.replacingOccurrences(of: #"^\s*(#{1,6}\s+|[-*]\s+)"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"!?\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
            line = line.unicodeScalars.filter {
                !CharacterSet.controlCharacters.contains($0) || $0 == "\t"
            }.map(String.init).joined()
            let text = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !text.isEmpty { lines.append(text) }
        }
        let text = lines.joined(separator: "\n")
        guard !text.isEmpty else { return nil }
        if text.count <= limit && message.utf8.count <= 16_384 { return text }
        // Long engineering answers often end with a short verification or outstanding issue.
        // Preserve that line along with the opening outcome when it would fall outside the excerpt.
        let outcome = lines.last { line in
            line.count <= 220 && line.range(
                of: #"\b(passed|failed|verified|blocked|unverified)\b"#,
                options: [.regularExpression, .caseInsensitive]) != nil
        }
        let ending = outcome.flatMap { text.prefix(limit).contains($0) ? nil : "\n" + $0 } ?? ""
        let prefix = text.prefix(limit - 1 - ending.count)
        let end = prefix.suffix(90).lastIndex(where: \.isWhitespace) ?? prefix.endIndex
        return String(prefix[..<end]) + "…" + ending
    }
}

/// Kept compatible with the original completion and activity file identifiers.
public func stableID(_ fields: [String]) -> UUID {
    let key = fields.joined(separator: "\u{0}")
    var bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
    bytes[6] = (bytes[6] & 0x0f) | 0x80
    bytes[8] = (bytes[8] & 0x3f) | 0x80
    return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
}
