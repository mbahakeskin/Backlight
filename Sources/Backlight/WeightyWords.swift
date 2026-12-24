import Foundation

/// The words that tell a press that is hard to take back (Weighty): paying, deleting, sending, in English and Turkish.
nonisolated enum WeightyWords {
    static let pay = ["pay", "pay now", "buy", "buy now", "purchase", "checkout", "check out", "place order", "place your order",
                      "complete order", "complete purchase", "confirm order", "confirm payment", "subscribe", "donate",
                      "öde", "ödeme yap", "ödemeyi yap", "ödemeyi tamamla", "satın al", "hemen al", "siparişi tamamla", "sipariş ver",
                      "siparişi ver", "siparişi onayla", "abone ol"]
    static let delete = ["delete", "delete account", "remove", "erase", "destroy", "permanently delete", "empty trash",
                         "sil", "kalıcı olarak sil", "hesabı sil", "hesabı kapat", "hesabımı kapat", "kaldır", "çöpü boşalt"]
    static let send = ["send", "send now", "post", "publish", "submit", "reply", "tweet", "share", "transfer",
                       "gönder", "yayınla", "paylaş", "yanıtla", "cevapla", "ilet", "transfer et"]

    /// Small letters whatever the language: "SİL", "SATIN AL" and "Sil" come out as the words above do. English rules make
    /// "SİL" an i with a dot of its own and leave "ı" for "I" out, so neither was known; here i, ı, I and İ are one letter.
    static func folded(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.lowercased().precomposedStringWithCanonicalMapping.unicodeScalars where scalar.value != 0x307 {
            out.append(scalar.value == 0x131 ? "i" : scalar)
        }
        return String(out)
    }

    /// Whether any of `texts` (what a control says of itself) has one of `words` in it, whole.
    static func any(_ words: [String], in texts: [String]) -> Bool {
        let said = texts.map { " " + folded($0).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ") + " " }
        return words.contains { word in
            let wanted = " " + folded(word) + " "
            return said.contains { $0.contains(wanted) }
        }
    }
}
