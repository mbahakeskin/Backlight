import Foundation

/// Files and playlists a site has made up can't end the program, and pieces of one file follow each other.
func testMedia() {
    let base = URL(string: "https://a.com/v/list.m3u8")!
    let one = HLS.parse("""
    #EXTM3U
    #EXTINF:4,
    #EXT-X-BYTERANGE:1000@0
    a.ts
    #EXTINF:4,
    #EXT-X-BYTERANGE:1000
    a.ts
    #EXTINF:4,
    #EXT-X-BYTERANGE:1000
    a.ts
    #EXT-X-ENDLIST
    """, at: base)
    same("pieces of one file", one.segments.map { "\($0.range!.0)-\($0.range!.1!)" }, ["0-999", "1000-1999", "2000-2999"])
    let max = Int64.max
    for bad in ["#EXT-X-BYTERANGE:\(max)@\(max)\na.ts", "#EXT-X-BYTERANGE:\(max)@1\na.ts\n#EXT-X-BYTERANGE:\(max)\na.ts", "#EXT-X-BYTERANGE:-5@-5\na.ts",
                "#EXT-X-BYTERANGE:0@0\na.ts", "#EXT-X-MEDIA-SEQUENCE:\(max)\na.ts\nb.ts", "#EXT-X-MEDIA-SEQUENCE:-1\na.ts", "#EXTINF:inf,\na.ts", "#EXTINF:nan,\na.ts", "#EXTINF:1e300,\na.ts"] {
        let list = HLS.parse("#EXTM3U\n" + bad, at: base)
        check("a range that can't be: \(bad.prefix(40))", list.segments.allSatisfy { s in (s.range.map { r in r.0 >= 0 && r.1! >= r.0 } ?? true) && s.sequence >= 0 && s.duration.isFinite && s.duration >= 0 && s.duration < 1e9 })
    }
    let key = HLS.parse("#EXT-X-KEY:METHOD=AES-128,URI=\"k\",IV=0x01\na.ts", at: base).segments.first?.key
    same("a short IV is as long as the cipher reads", key?.iv, Data(repeating: 0, count: 15) + [1])

    func box(_ type: String, _ body: [UInt8], size: UInt32? = nil) -> [UInt8] {
        let n = size ?? UInt32(body.count + 8)
        return [UInt8(n >> 24), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] + Array(type.utf8) + body
    }
    let ftyp = box("ftyp", [0, 0, 0, 0])
    for big: [UInt8] in [[255, 255, 255, 255, 255, 255, 255, 255], [127, 255, 255, 255, 255, 255, 255, 255], [128, 0, 0, 0, 0, 0, 0, 0]] {
        check("a box of \(big[0])… bytes", MP4Probe.read(Data(ftyp + box("moov", big + [0, 0, 0, 0], size: 1))) != nil)
        check("the same, second", MP4Probe.read(Data(ftyp + box("free", big, size: 1) + ftyp)) != nil)
    }
    // Boxes in boxes in boxes, as deep as the most that is fetched (1.5 MB) can hold.
    var deep: [UInt8] = []
    let levels = 180_000
    for i in 0..<levels { deep += box("moov", [], size: UInt32((levels - i) * 8)) }
    check("boxes \(levels) deep", MP4Probe.read(Data(ftyp + deep)) != nil)
    // A picture of 640x360 that runs 2 s, as it was read before.
    var tkhd = [UInt8](repeating: 0, count: 84); tkhd[76] = 2; tkhd[77] = 128; tkhd[80] = 1; tkhd[81] = 104
    let mvhd: [UInt8] = [0, 0, 0, 0] + [0, 0, 0, 0, 0, 0, 0, 0] + [0, 0, 3, 232] + [0, 0, 7, 208]
    let hdlr: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0] + Array("vide".utf8)
    let info = MP4Probe.read(Data(ftyp + box("moov", box("mvhd", mvhd) + box("trak", box("tkhd", tkhd) + box("mdia", box("hdlr", hdlr))))))
    check("a sound file is read as before", info?.kind == .video && info?.width == 640 && info?.height == 360 && info?.duration == 2, "\(String(describing: info))")
}
