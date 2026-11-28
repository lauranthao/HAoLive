// DouyuVodSigner.swift
// HAo Live — Douyu VOD signing (port of the ref's live_vod DouyuVodSigner,
// data-only: parses the daily ub98484234 descriptor, bounded XTEA decode
// + TEA sign; never evaluates JavaScript).
// Pure Swift + Foundation only, so the Linux harness can run it too.

import Foundation

/// Douyu VOD daily signing descriptor changed shape.
struct DouyuVodSignerError: Error, CustomStringConvertible {
    var description: String { "Douyu VOD signing descriptor changed" }
}

private func invalid() -> Never { fatalError("Douyu VOD signing descriptor changed") }

struct DouyuVodSigner {
    let version: String
    private let key: [UInt32] // TEA key, 4 words
    private let operations: [Mutation]

    private struct Mutation {
        let index: Int
        let operation: String // "+", "-", "^", "<<", ">>>"
        let key: Int
    }

    // MARK: - Parse

    static func fromScript(_ script: String) throws -> DouyuVodSigner {
        guard script.count <= 131072 else { throw DouyuVodSignerError() }
        let source = script.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        // First [..] array with >= 16 values.
        guard let initial = firstLongArray(in: source) else { throw DouyuVodSignerError() }
        guard initial.count % 2 == 0, initial.count <= 4096 else { throw DouyuVodSignerError() }
        let rounds = try array(source, name: "rk")
        let key = try array(source, name: "k", length: 4)
        let xor = try array(source, name: "k2", length: 2)
        let look = try array(source, name: "lk", length: 2)
        guard rounds.count * 2 == initial.count, rounds.allSatisfy({ $0 >= 1 && $0 <= 128 }) else {
            throw DouyuVodSignerError()
        }
        guard let prefix = firstMatch(#"for\(varO=0;O<(\d+);O\+\+\)\{v\[O\]\^=(0x[0-9a-f]+);\}"#, in: source),
              let prefixCount = Int(prefix[1]), prefixCount == initial.count,
              let prefixXor = UInt32(prefix[2].dropFirst(2), radix: 16),
              let prefixFullRange = firstMatchRange(#"for\(varO=0;O<(\d+);O\+\+\)\{v\[O\]\^=(0x[0-9a-f]+);\}"#, in: source),
              let loopRange = source.range(of: "for(varI=0;", range: prefixFullRange.upperBound..<source.endIndex) else {
            throw DouyuVodSignerError()
        }
        let mutationsRegion = String(source[prefixFullRange.upperBound..<loopRange.lowerBound])
        let mutations = try parseOperations(mutationsRegion, target: "v", key: "lk", count: initial.count, keys: 2)
        var values = initial.map { $0 ^ prefixXor }
        apply(&values, keys: look, operations: mutations)
        // XTEA decode, pairs.
        for at in stride(from: 0, to: values.count, by: 2) {
            var a = values[at] ^ xor[0]
            var b = values[at + 1] ^ xor[1]
            var total = UInt32(0x9e3779b9) &* UInt32(rounds[at / 2])
            for _ in 0..<rounds[at / 2] {
                b = b &- ((((a &<< 4) ^ (a >> 5)) &+ a) ^ (total &+ key[Int((total >> 11) & 3)]))
                total = total &- 0x9e3779b9
                a = a &- ((((b &<< 4) ^ (b >> 5)) &+ b) ^ (total &+ key[Int(total & 3)]))
            }
            values[at] = a ^ xor[1]
            values[at + 1] = b ^ xor[0]
        }
        // Reverse XOR chain.
        for at in stride(from: values.count - 1, to: 0, by: -1) {
            values[at] ^= values[at - 1]
        }
        guard let suffix = firstMatch(#"v\[0\]\^=(0x[0-9a-f]+);varstrc="#, in: source),
              let suffixXor = UInt32(suffix[1].dropFirst(2), radix: 16) else {
            throw DouyuVodSignerError()
        }
        values[0] ^= suffixXor
        // Latin-1 decode: each byte is one code point.
        var bytes = [UInt8]()
        bytes.reserveCapacity(values.count * 4)
        for value in values {
            for byte in 0..<4 { bytes.append(UInt8((value >> (byte * 8)) & 0xff)) }
        }
        let decoded = String(String.UnicodeScalarView(bytes.map { UnicodeScalar($0) }))
        let program = decoded
            .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\0", with: "")
        guard let versionMatch = firstMatch(#"varcb=\w+\+\w+\+\w+\+"(\d{10,24})";varrb=CryptoJS\.MD5\(cb\)\.toString\(\);"#, in: program) else {
            throw DouyuVodSignerError()
        }
        let version = versionMatch[1]
        let teaKey = try array(program, name: "k2", length: 4)
        let teaEnd = "re[I*2+1]=v1;}"
        guard let begin = program.range(of: teaEnd),
              let end = program.range(of: "{varhc="),
              end.lowerBound > begin.upperBound,
              program.contains("for(i=0;i<32;i++)"),
              program.contains("vardelta=0x9e3779b9;"),
              program.contains("\"v=\(version)\"") else {
            throw DouyuVodSignerError()
        }
        let opsRegion = String(program[begin.upperBound..<end.lowerBound])
        let operations = try parseOperations(opsRegion, target: "re", key: "k2", count: 4, keys: 4)
        return DouyuVodSigner(version: version, key: teaKey, operations: operations)
    }

    // MARK: - Sign

    /// Signs a video request. `did` is this client's anonymous 32-hex device id.
    func form(pointId: String, videoId: String, did: String, seconds: Int) throws -> [String: String] {
        guard pointId.range(of: #"^\d{1,20}$"#, options: .regularExpression) != nil,
              videoId.range(of: #"^[A-Za-z0-9]{1,64}$"#, options: .regularExpression) != nil,
              did.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil,
              seconds >= 1 else {
            throw DouyuVodSignerError()
        }
        let digest = MD5.digest(Array("\(pointId)\(did)\(seconds)\(version)".utf8))
        var values = [UInt32]()
        for at in stride(from: 0, to: 16, by: 4) {
            values.append(UInt32(digest[at]) | (UInt32(digest[at + 1]) << 8) | (UInt32(digest[at + 2]) << 16) | (UInt32(digest[at + 3]) << 24))
        }
        for pair in 0..<2 {
            var a = values[pair * 2]
            var b = values[pair * 2 + 1]
            var total: UInt32 = 0
            for _ in 0..<32 {
                total = total &+ 0x9e3779b9
                a = a &+ ((((b &<< 4) &+ key[0]) ^ (b &+ total) ^ ((b >> 5) &+ key[1])))
                b = b &+ ((((a &<< 4) &+ key[2]) ^ (a &+ total) ^ ((a >> 5) &+ key[3])))
            }
            values[pair * 2] = a
            values[pair * 2 + 1] = b
        }
        Self.apply(&values, keys: key, operations: operations)
        var signature = ""
        for value in values {
            for byte in 0..<4 {
                signature += String(format: "%02x", (value >> (byte * 8)) & 0xff)
            }
        }
        return ["v": version, "did": did, "tt": "\(seconds)", "sign": signature, "vid": videoId]
    }

    // MARK: - Helpers

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let range = firstMatchRange(pattern, in: text) else { return nil }
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(range, in: text)) else {
            return nil
        }
        var groups: [String] = []
        for i in 0..<m.numberOfRanges {
            let r = m.range(at: i)
            groups.append(r.location == NSNotFound ? "" : (text as NSString).substring(with: r))
        }
        groups[0] = "" // keep index 1-based like Dart groups
        return groups
    }

    private static func firstMatchRange(_ pattern: String, in text: String) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        return Range(m.range, in: text)
    }

    private static func firstLongArray(in source: String) -> [UInt32]? {
        guard let regex = try? NSRegularExpression(pattern: #"var\w+=\[([0-9a-fx,]+)\]"#) else { return nil }
        let matches = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
        for m in matches {
            let inner = (source as NSString).substring(with: m.range(at: 1))
            if let values = try? numbers(inner), values.count >= 16 { return values }
        }
        return nil
    }

    private static func array(_ source: String, name: String, length: Int? = nil) throws -> [UInt32] {
        guard let regex = try? NSRegularExpression(pattern: "var\(name)=\\[([0-9a-fx,]+)\\]"),
              let m = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) else {
            throw DouyuVodSignerError()
        }
        let values = try numbers((source as NSString).substring(with: m.range(at: 1)))
        if let length, values.count != length { throw DouyuVodSignerError() }
        return values
    }

    private static func numbers(_ text: String) throws -> [UInt32] {
        let tokens = text.split(separator: ",")
        guard tokens.count <= 4096 else { throw DouyuVodSignerError() }
        var values: [UInt32] = []
        for token in tokens {
            let t = String(token)
            let value: UInt32?
            if t.hasPrefix("0x") {
                value = UInt32(t.dropFirst(2), radix: 16)
            } else if t.range(of: #"^\d{1,10}$"#, options: .regularExpression) != nil {
                value = UInt32(t)
            } else {
                value = nil
            }
            guard let value, value <= 0xffffffff else { throw DouyuVodSignerError() }
            values.append(value)
        }
        return values
    }

    private static func parseOperations(_ source: String, target: String, key: String, count: Int, keys: Int) throws -> [Mutation] {
        let arithmeticPattern = "^\(target)\\[(\\d+)\\]([+^\\-])=\(key)\\[(\\d+)\\]$"
        let rotatePattern = "^\(target)\\[(\\d+)\\]=\\(\(target)\\[\\1\\](<<|>>>)\\(\(key)\\[(\\d+)\\]%16\\)\\)\\|\\(\(target)\\[\\1\\](>>>|<<)\\(32-\\(\(key)\\[\\3\\]%16\\)\\)\\)$"
        guard let arithmetic = try? NSRegularExpression(pattern: arithmeticPattern),
              let rotate = try? NSRegularExpression(pattern: rotatePattern) else {
            throw DouyuVodSignerError()
        }
        var result: [Mutation] = []
        for statement in source.split(separator: ";").map(String.init).filter({ !$0.isEmpty }) {
            let range = NSRange(statement.startIndex..., in: statement)
            var index = -1, keyIndex = -1, operation = ""
            var isRotate = false
            if let m = arithmetic.firstMatch(in: statement, range: range) {
                index = Int((statement as NSString).substring(with: m.range(at: 1))) ?? -1
                operation = (statement as NSString).substring(with: m.range(at: 2))
                keyIndex = Int((statement as NSString).substring(with: m.range(at: 3))) ?? -1
            } else if let m = rotate.firstMatch(in: statement, range: range) {
                index = Int((statement as NSString).substring(with: m.range(at: 1))) ?? -1
                operation = (statement as NSString).substring(with: m.range(at: 2))
                keyIndex = Int((statement as NSString).substring(with: m.range(at: 3))) ?? -1
                let second = (statement as NSString).substring(with: m.range(at: 4))
                if second == operation { throw DouyuVodSignerError() }
                isRotate = true
            } else {
                throw DouyuVodSignerError()
            }
            guard index >= 0, index < count, keyIndex >= 0, keyIndex < keys else {
                throw DouyuVodSignerError()
            }
            _ = isRotate
            result.append(Mutation(index: index, operation: operation, key: keyIndex))
            if result.count > 8192 { throw DouyuVodSignerError() }
        }
        return result
    }

    private static func apply(_ values: inout [UInt32], keys: [UInt32], operations: [Mutation]) {
        for op in operations {
            let value = values[op.index]
            let k = keys[op.key]
            let shift = Int(k % 16)
            switch op.operation {
            case "+": values[op.index] = value &+ k
            case "-": values[op.index] = value &- k
            case "^": values[op.index] = value ^ k
            case "<<": values[op.index] = (value &<< shift) | (value >> ((32 - shift) % 32))
            case ">>>": values[op.index] = (value >> shift) | (value &<< ((32 - shift) % 32))
            default: invalid()
            }
        }
    }
}
