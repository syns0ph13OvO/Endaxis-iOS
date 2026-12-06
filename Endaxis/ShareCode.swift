import Foundation

struct SharePayload: Codable {
    let schema: Int
    let names: [String]
    let steps: [AxisStep]
}

enum ShareError: LocalizedError {
    case malformed, invalid, checksum

    var errorDescription: String? {
        switch self {
        case .malformed: "分享码前缀或结构不正确"
        case .invalid: "分享码内容不符合规范"
        case .checksum: "校验失败，分享码可能缺少字符"
        }
    }
}

enum ShareCodec {
    static func encode(names: [String], steps: [AxisStep]) throws -> String {
        guard names.count == 4, steps.count <= 100, steps.allSatisfy(\.isValid) else { throw ShareError.invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(SharePayload(schema: 1, names: names, steps: steps))
        let json = String(decoding: data, as: UTF8.self)
        let payload = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "ZMD1.\(payload).\(crc32(json))"
    }

    static func decode(_ code: String) throws -> SharePayload {
        let parts = code.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "ZMD1" else { throw ShareError.malformed }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64), let json = String(data: data, encoding: .utf8) else {
            throw ShareError.malformed
        }
        guard crc32(json) == parts[2] else { throw ShareError.checksum }
        let payload = try JSONDecoder().decode(SharePayload.self, from: data)
        guard payload.schema == 1, payload.names.count == 4,
              payload.steps.count <= 100, payload.steps.allSatisfy(\.isValid) else { throw ShareError.invalid }
        return payload
    }

    private static func crc32(_ text: String) -> String {
        var crc = UInt32.max
        for byte in text.utf8 {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xEDB88320 : 0)
            }
        }
        return String((crc ^ UInt32.max), radix: 16, uppercase: false).leftPadding(toLength: 8, withPad: "0")
    }
}

private extension String {
    func leftPadding(toLength: Int, withPad character: Character) -> String {
        String(repeating: String(character), count: max(0, toLength - count)) + self
    }
}
