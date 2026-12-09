import CoreFoundation
import Foundation

enum EMLMessage {
    private static let sender = "yuchodebit@jp-bank.japanpost.jp"

    static func plainText(from data: Data) throws -> String {
        // Preserve each byte until the MIME part's transfer encoding and charset are known.
        let raw = String(decoding: data.map(UInt16.init), as: UTF16.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
        guard let message = Part(raw) else {
            throw ImportFailure("EMLのヘッダーと本文を読み取れません。")
        }
        let from = message.headers["from", default: []]
        guard from.count == 1, senderAddress(from[0]) == sender else {
            throw ImportFailure("Fromヘッダーにゆうちょデビットの送信元アドレスがありません。")
        }
        guard let body = message.plainText(), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ImportFailure("EMLからテキスト本文を取得できません。文字コードとファイル形式を確認してください。")
        }
        return body
    }

    private static func senderAddress(_ field: String) -> String {
        if let bracket = field.lastIndex(of: "<"), field.last == ">" {
            return field[field.index(after: bracket)..<field.index(before: field.endIndex)]
                .trimmingCharacters(in: .whitespaces).lowercased()
        }
        return field.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private struct Part {
        private(set) var headers: [String: [String]] = [:]
        let body: Substring

        init?(_ raw: String) {
            guard let separator = raw.range(of: "\n\n") else { return nil }
            body = raw[separator.upperBound...]
            var name: String?
            for line in raw[..<separator.lowerBound].split(separator: "\n") {
                if line.first == " " || line.first == "\t" {
                    guard let name, let last = headers[name]?.indices.last else { return nil }
                    headers[name]?[last] += " " + line.trimmingCharacters(in: .whitespaces)
                } else {
                    guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { return nil }
                    let key = line[..<colon].lowercased()
                    name = key
                    headers[key, default: []].append(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
                }
            }
        }

        func plainText(depth: Int = 0) -> String? {
            guard depth < 16 else { return nil }
            let disposition = headers["content-disposition"]?.first ?? ""
            let contentType = headers["content-type"]?.first ?? "text/plain"
            let mimeType = contentType.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
            guard disposition.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() != "attachment",
                  EMLMessage.parameter("filename", in: disposition) == nil,
                  EMLMessage.parameter("name", in: contentType) == nil else { return nil }

            if mimeType?.hasPrefix("multipart/") == true {
                guard let boundary = EMLMessage.parameter("boundary", in: contentType), !boundary.isEmpty else { return nil }
                return multipartText(boundary: boundary, depth: depth)
            }
            guard mimeType == "text/plain" else { return nil }
            let bytes = Data(body.utf16.map(UInt8.init))
            let decoded: Data?
            switch headers["content-transfer-encoding"]?.first?.lowercased() ?? "7bit" {
            case "7bit", "8bit", "binary": decoded = bytes
            case "base64": decoded = Data(base64Encoded: Data(bytes.filter { ![9, 10, 13, 32].contains($0) }))
            case "quoted-printable": decoded = EMLMessage.decodeQuotedPrintable(Array(bytes))
            default: return nil
            }
            guard let decoded else { return nil }
            let charset = EMLMessage.parameter("charset", in: contentType) ?? "utf-8"
            let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            guard encoding != kCFStringEncodingInvalidId else { return nil }
            return String(data: decoded, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))
        }

        private func multipartText(boundary: String, depth: Int) -> String? {
            let marker = "--" + boundary
            var lines: [Substring]?
            for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
                let delimiter = line.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix(marker), delimiter == marker || delimiter == marker + "--" {
                    if let lines, let text = Part(lines.joined(separator: "\n"))?.plainText(depth: depth + 1),
                       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return text
                    }
                    if delimiter == marker + "--" { return nil }
                    lines = []
                } else {
                    lines?.append(line)
                }
            }
            return nil
        }
    }

    private static func parameter(_ name: String, in header: String) -> String? {
        let pattern = #";\s*"# + name + #"\s*=\s*(?:"([^"]*)"|([^;\s]+))"#
        let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        guard let match = regex?.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)) else { return nil }
        return (1...2).compactMap { Range(match.range(at: $0), in: header).map { String(header[$0]) } }.first
    }

    private static func decodeQuotedPrintable(_ bytes: [UInt8]) -> Data? {
        var decoded = Data()
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte != 61 {
                decoded.append(byte)
            } else if index < bytes.count, bytes[index] == 10 {
                index += 1
            } else {
                guard index + 1 < bytes.count,
                      let high = hex(bytes[index]), let low = hex(bytes[index + 1]) else { return nil }
                decoded.append(high * 16 + low)
                index += 2
            }
        }
        return decoded
    }

    private static func hex(_ value: UInt8) -> UInt8? {
        switch value {
        case 48...57: value - 48
        case 65...70: value - 55
        case 97...102: value - 87
        default: nil
        }
    }
}
