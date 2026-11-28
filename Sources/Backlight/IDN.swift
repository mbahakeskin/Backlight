import Foundation

// A host as a person reads it. WebKit keeps and sends an international name in its xn-- form; shown that way,
// "türkiye.com" read "xn--trkiye-3ya.com". So each xn-- label is decoded (RFC 3492) when it can't pass for another
// name: one that is all Latin letters (Turkish's ç ğ ı ö ş ü among them), or all of one script that has no letters
// shaped like Latin ones (Chinese, Japanese, Korean, Arabic, Hebrew, Thai, Devanagari). Cyrillic, Greek, Armenian and
// any mix of scripts stay in xn-- form, so "аpple.com" with a Cyrillic а never reads as apple.com (Chromium's IDN
// spoof checker keeps the same ones back; yab's IDN.swift).
enum IDN {
    static func readable(_ host: String) -> String {
        guard host.contains("xn--") else { return host }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map { label -> String in
            let text = String(label)
            guard text.lowercased().hasPrefix("xn--"), let decoded = decode(String(text.dropFirst(4))), safe(decoded) else { return text }
            return decoded
        }
        return labels.joined(separator: ".")
    }

    private enum Script { case latin, cjk, arabic, hebrew, thai, devanagari, other }

    private static func script(_ scalar: Unicode.Scalar) -> Script? {
        let v = scalar.value
        if scalar.isASCII { return (scalar.properties.isAlphabetic || ("0"..."9").contains(Character(scalar)) || scalar == "-") ? .latin : .other }
        switch v {
        case 0x00C0...0x024F, 0x1E00...0x1EFF: return scalar.properties.isAlphabetic ? .latin : .other
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0x1100...0x11FF: return .cjk
        case 0x0600...0x06FF: return .arabic
        case 0x0590...0x05FF: return .hebrew
        case 0x0E00...0x0E7F: return .thai
        case 0x0900...0x097F: return .devanagari
        default: return .other
        }
    }

    private static func safe(_ label: String) -> Bool {
        var seen: Script?
        for scalar in label.unicodeScalars {
            guard let kind = script(scalar), kind != .other else { return false }
            // Digits and hyphens go with any script.
            if scalar.isASCII, !scalar.properties.isAlphabetic { continue }
            if let seen, seen != kind { return false }
            seen = kind
        }
        return seen != nil
    }

    /// RFC 3492's decoding of a label without its "xn--"; nil for one that isn't valid.
    static func decode(_ input: String) -> String? {
        let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700
        var n = 128, i = 0, bias = 72
        var output: [Unicode.Scalar] = []
        let chars = Array(input.unicodeScalars)
        var start = 0
        if let last = chars.lastIndex(of: "-") {
            for c in chars[..<last] { guard c.isASCII else { return nil }; output.append(c) }
            start = last + 1
        }
        func digit(_ c: Unicode.Scalar) -> Int? {
            switch c.value {
            case 0x30...0x39: return Int(c.value) - 22
            case 0x41...0x5A: return Int(c.value) - 0x41
            case 0x61...0x7A: return Int(c.value) - 0x61
            default: return nil
            }
        }
        func adapt(_ delta: Int, _ count: Int, _ first: Bool) -> Int {
            var delta = first ? delta / damp : delta / 2
            delta += delta / count
            var k = 0
            while delta > ((base - tMin) * tMax) / 2 { delta /= base - tMin; k += base }
            return k + (base - tMin + 1) * delta / (delta + skew)
        }
        var index = start
        while index < chars.count {
            let oldI = i
            var w = 1, k = base
            while true {
                guard index < chars.count, let d = digit(chars[index]) else { return nil }
                index += 1
                i += d * w
                let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                if d < t { break }
                w *= base - t
                k += base
                if i > 0x10FFFF * 4 { return nil }
            }
            bias = adapt(i - oldI, output.count + 1, oldI == 0)
            n += i / (output.count + 1)
            i %= output.count + 1
            guard let scalar = Unicode.Scalar(n) else { return nil }
            output.insert(scalar, at: i)
            i += 1
        }
        var text = ""
        text.unicodeScalars.append(contentsOf: output)
        return text
    }
}
