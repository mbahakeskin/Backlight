import Foundation

/// What is asked about before it is pressed, in capitals and in Turkish too.
func testWeighty() {
    for text in ["Sil", "SİL", "sil", "HESABI SİL", "Hesabı sil", "KALDIR", "Kaldır", "Delete", "DELETE ACCOUNT", "Sil (3)", "🗑 Sil"] {
        check("deletes: \(text)", WeightyWords.any(WeightyWords.delete, in: [text]))
    }
    for text in ["SATIN AL", "Satın al", "SİPARİŞ VER", "SİPARİŞİ TAMAMLA", "Ödeme Yap", "ÖDE", "Pay $20", "BUY NOW", "Şimdi öde", "O\u{308}de"] {
        check("pays: \(text)", WeightyWords.any(WeightyWords.pay, in: [text]))
    }
    for text in ["Silgi", "Payload", "Paylaş", "Mode", "Kaldırım", "Silver"] {
        check("neither: \(text)", !WeightyWords.any(WeightyWords.pay + WeightyWords.delete, in: [text]))
    }
    check("PAYLAŞ sends", WeightyWords.any(WeightyWords.send, in: ["PAYLAŞ"]))
    check("any of several texts", WeightyWords.any(WeightyWords.delete, in: ["x", "", "Hesabı Sil"]))
}
