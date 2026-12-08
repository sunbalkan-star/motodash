import Foundation

// MARK: - ダミー値(センサー無しで TPMS カードの状態色・低圧通知を確認する)

/// ダミー値のシナリオ。センサー画面(TPMS カードをタップ)で選ぶ。
/// アプリを再起動すると必ず「オフ」に戻る(走行中にダミー値を本物と取り違えないため保存しない)。
enum TPMSDemoScenario: String, CaseIterable, Identifiable {
    case off
    case normal     // 前後とも適正 → 通常色
    case caution    // 後輪が注意域 → アンバー
    case low        // 後輪が低圧 → 赤 + 低圧通知
    case lost       // 後輪の信号ロスト → "-.--"(dim)
    case sweep      // 後輪が 2.6 → 1.7 bar へ徐々に下がる(60 秒周期)→ 色の切り替わりと通知

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off:     return "オフ(実センサー)"
        case .normal:  return "正常"
        case .caution: return "後輪 注意"
        case .low:     return "後輪 低圧(通知あり)"
        case .lost:    return "後輪 信号ロスト"
        case .sweep:   return "後輪 だんだん低下"
        }
    }

    /// 経過秒 t のときの (空気圧 bar, 温度 ℃)。nil = その輪は信号ロスト
    func values(_ pos: WheelPosition, elapsed t: TimeInterval) -> (bar: Double, temp: Double)? {
        if pos == .front { return (2.50, 28) }
        switch self {
        case .off:     return nil
        case .normal:  return (2.40, 31)
        case .caution: return (TPMSThreshold.cautionBar - 0.1, 32)   // 既定 2.1
        case .low:     return (TPMSThreshold.lowBar - 0.2, 33)       // 既定 1.8
        case .lost:    return nil
        case .sweep:
            // 0〜50 秒で 2.6 → 1.7 に直線で下げ、残り 10 秒は 1.7 のまま
            let phase = t.truncatingRemainder(dividingBy: 60)
            let bar = 2.6 - 0.9 * min(phase, 50) / 50
            return ((bar * 100).rounded() / 100, 34)
        }
    }
}

extension TPMSDemoScenario {
    /// 実センサーと同じ 18 バイトの Manufacturer Data を組み立てる。
    /// これを `CommonChineseTPMSParser` に通すので、パーサーの読み取り位置の確認も兼ねる。
    static func packet(bar: Double, temp: Double, battery: UInt8 = 87) -> Data {
        var d = Data(count: 18)
        d[0] = 0x00; d[1] = 0x01                               // Company ID(ダミー)
        for i in 2...7 { d[i] = UInt8(0xA0 + i) }               // センサーアドレス(ダミー)
        let pa = UInt32((bar * 100_000).rounded())
        let centi = UInt32(bitPattern: Int32((temp * 100).rounded()))
        for i in 0..<4 {
            d[8 + i]  = UInt8((pa >> (8 * UInt32(i))) & 0xFF)
            d[12 + i] = UInt8((centi >> (8 * UInt32(i))) & 0xFF)
        }
        d[16] = battery
        d[17] = 0
        return d
    }

    /// ダミーセンサーの ID(前後で固定)
    static func sensorID(_ pos: WheelPosition) -> UUID {
        UUID(uuidString: pos == .front
             ? "00000000-0000-0000-0000-00000000DE01"
             : "00000000-0000-0000-0000-00000000DE02")!
    }
}
