import Foundation

// HLS playlists, read (StreamSaver fetches what they name).
enum HLS {
    struct Key { let url: URL; let iv: Data? }
    struct Segment {
        let url: URL
        let range: (Int64, Int64?)?
        let key: Key?
        let sequence: Int
        let duration: Double
    }
    struct Variant { let url: URL; let bandwidth: Int; let audio: String? }
    struct Media {
        let type: String
        let group: String
        let url: URL?
        let isDefault: Bool
    }
    struct Playlist {
        var variants: [Variant] = []
        var media: [Media] = []
        var segments: [Segment] = []
        var map: (url: URL, range: (Int64, Int64?)?)?
        var ended = false
        var encrypted = false
        var isMaster: Bool { !variants.isEmpty }
        var duration: Double { segments.reduce(0) { $0 + $1.duration } }
    }

    /// "KEY=value,KEY2="quoted, value"" as a dictionary.
    static func attributes(_ text: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var key = "", value = "", inKey = true, quoted = false
        func flush() { if !key.isEmpty { result[key.trimmingCharacters(in: .whitespaces)] = value }; key = ""; value = ""; inKey = true }
        for character in text {
            if inKey { if character == "=" { inKey = false } else { key.append(character) } }
            else if character == "\"" { quoted.toggle() }
            else if character == ",", !quoted { flush() }
            else { value.append(character) }
        }
        flush()
        return result
    }

    static func parse(_ text: String, at base: URL) -> Playlist {
        var playlist = Playlist()
        var pending: (bandwidth: Int, audio: String?)?
        var duration = 0.0
        var sequence = 0
        var key: Key?
        var range: (Int64, Int64?)?
        var lastEnd: Int64 = 0
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                if line.hasPrefix("#EXT-X-STREAM-INF:") {
                    let a = attributes(line.dropFirst("#EXT-X-STREAM-INF:".count))
                    pending = (Int(a["BANDWIDTH"] ?? "") ?? 0, a["AUDIO"])
                } else if line.hasPrefix("#EXT-X-MEDIA:") {
                    let a = attributes(line.dropFirst("#EXT-X-MEDIA:".count))
                    playlist.media.append(Media(type: a["TYPE"] ?? "", group: a["GROUP-ID"] ?? "", url: a["URI"].flatMap { URL(string: $0, relativeTo: base)?.absoluteURL }, isDefault: a["DEFAULT"] == "YES"))
                } else if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                    sequence = max(0, Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) ?? 0)
                } else if line.hasPrefix("#EXTINF:") {
                    // A day at most: what a site writes there is added up and counted with ("inf" is a number too).
                    let told = Double(line.dropFirst("#EXTINF:".count).split(separator: ",").first ?? "") ?? 0
                    duration = told.isFinite ? min(max(told, 0), 86_400) : 0
                } else if line.hasPrefix("#EXT-X-KEY:") {
                    let a = attributes(line.dropFirst("#EXT-X-KEY:".count))
                    switch a["METHOD"] ?? "NONE" {
                    case "NONE": key = nil
                    case "AES-128":
                        if let uri = a["URI"], let url = URL(string: uri, relativeTo: base)?.absoluteURL {
                            key = Key(url: url, iv: a["IV"].flatMap(hex).map(block))
                        }
                    default: playlist.encrypted = true
                    }
                } else if line.hasPrefix("#EXT-X-MAP:") {
                    let a = attributes(line.dropFirst("#EXT-X-MAP:".count))
                    if let uri = a["URI"], let url = URL(string: uri, relativeTo: base)?.absoluteURL {
                        playlist.map = (url, a["BYTERANGE"].flatMap { byteRange($0, previous: 0) })
                    }
                } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                    range = byteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count)), previous: lastEnd)
                } else if line == "#EXT-X-ENDLIST" {
                    playlist.ended = true
                }
                continue
            }
            guard let url = URL(string: line, relativeTo: base)?.absoluteURL else { continue }
            if let pending {
                playlist.variants.append(Variant(url: url, bandwidth: pending.bandwidth, audio: pending.audio))
            } else {
                playlist.segments.append(Segment(url: url, range: range, key: key, sequence: sequence, duration: duration))
                if let range, let end = range.1 { lastEnd = end + 1 }
                sequence &+= 1
                if sequence < 0 { sequence = 0 }
            }
            pending = nil
            range = nil
        }
        return playlist
    }

    /// "length@offset" (the offset left out: where the last one ended), as the first byte and the last. Nil when the numbers
    /// can't be those of a file.
    private static func byteRange(_ text: String, previous: Int64 = 0) -> (Int64, Int64?)? {
        let parts = text.split(separator: "@")
        guard let length = Int64(parts.first ?? ""), length > 0 else { return nil }
        let offset = parts.count > 1 ? Int64(parts[1]) ?? previous : previous
        guard offset >= 0, offset < Int64.max - length else { return nil }
        return (offset, offset + length - 1)
    }

    /// As long as a cipher's block, which is what is read of it: a shorter number has zeros before it.
    private static func block(_ iv: Data) -> Data { Data(repeating: 0, count: max(0, 16 - iv.count)) + iv.suffix(16) }

    private static func hex(_ text: String) -> Data? {
        var digits = text.lowercased()
        if digits.hasPrefix("0x") { digits = String(digits.dropFirst(2)) }
        guard digits.count % 2 == 0 else { return nil }
        var data = Data()
        var index = digits.startIndex
        while index < digits.endIndex {
            let next = digits.index(index, offsetBy: 2)
            guard let byte = UInt8(digits[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }
}
