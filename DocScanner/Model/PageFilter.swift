import Foundation

/// ページに適用する画像フィルタの種類。
enum PageFilter: String, CaseIterable, Codable, Identifiable {
    /// フィルタなし（撮影画像そのまま）。
    case original
    /// コントラスト・彩度を強めシャープ化した強調フィルタ。
    case enhanced
    /// 彩度 0 のグレースケール。
    case grayscale

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        if rawValue == "blackAndWhite" {
            self = .grayscale
        } else if let filter = Self(rawValue: rawValue) {
            self = filter
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown page filter: \(rawValue)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// Identifiable 準拠用の id。rawValue をそのまま返す。
    var id: String { rawValue }

    /// UI 表示用の英語名を返す。
    /// - 入力: なし
    /// - 出力: フィルタの表示名
    /// - 処理: ケースごとの固定文字列を返す
    var displayName: String {
        switch self {
        case .original: return "Original"
        case .enhanced: return "Enhanced"
        case .grayscale: return "Grayscale"
        }
    }
}
