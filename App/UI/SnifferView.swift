import SwiftUI

/// BLEスニファー兼センサー割当画面。
/// TPMSセンサー購入後の流れ:
///   1. センサーをタイヤに装着(走行で加圧検知するタイプは少し走る)
///   2. この画面で電波の強いデバイスを特定(Manufacturer Dataのhexを確認)
///   3. 「フロント」「リア」ボタンで割当て → ダッシュボードに反映
///   4. 値が出ない場合は hex をメモしてパーサーを調整
struct SnifferView: View {
    @EnvironmentObject var tpms: TPMSManager
    @EnvironmentObject var sniffer: BLESniffer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Circle()
                            .fill(tpms.bluetoothReady ? .green : .red)
                            .frame(width: 10, height: 10)
                        Text(tpms.bluetoothReady ? "Bluetooth ON / スキャン中" : "Bluetooth OFF")
                            .font(.caption)
                        Spacer()
                        Text("\(sniffer.packets.count)台検出")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("スニファー")
                } footer: {
                    Text("Manufacturer Data を持つBLEデバイスのみ表示。TPMSセンサーは名前に「TPMS」を含むことが多い。")
                }

                Section("検出デバイス(電波強度順)") {
                    if sniffer.packets.isEmpty {
                        Text("スキャン中…(センサーは加圧時のみ発信する機種あり)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(sniffer.packets) { packet in
                        packetRow(packet)
                    }
                }

                Section {
                    Picker("ダミー値", selection: $tpms.demoScenario) {
                        ForEach(TPMSDemoScenario.allCases) { Text($0.label).tag($0) }
                    }
                    if tpms.isDemo {
                        ForEach(WheelPosition.allCases, id: \.self) { pos in
                            HStack {
                                Text(pos == .front ? "フロント" : "リア")
                                Spacer()
                                Text(demoValueText(pos))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("テスト表示(センサー無しで確認)")
                } footer: {
                    Text(String(format: "ダミー値の間は実センサーを無視し、カードに「テスト」と出ます。アプリを再起動するとオフに戻ります。注意 %.1f bar 未満=アンバー / 低圧 %.1f bar 未満=赤+通知。",
                                TPMSThreshold.cautionBar, TPMSThreshold.lowBar))
                }

                Section("現在の割当") {
                    ForEach(WheelPosition.allCases, id: \.self) { pos in
                        HStack {
                            Text(pos == .front ? "フロント" : "リア")
                            Spacer()
                            if let id = tpms.assignments[pos] {
                                Text(shortID(id))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Button("解除") { tpms.clearAssignment(pos) }
                                    .font(.caption)
                                    .tint(.red)
                            } else {
                                Text("未割当")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
            }
            // 表示中だけ生パケットを記録(閉じたら停止・破棄)
            .onAppear { sniffer.isActive = true }
            .onDisappear { sniffer.isActive = false }
            .navigationTitle("TPMSセンサー設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
        }
    }

    private func packetRow(_ packet: RawBLEPacket) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(packet.localName ?? "(名称不明)")
                    .font(.subheadline)
                    .bold()
                    .lineLimit(1)
                Spacer()
                Text("\(packet.rssi) dBm")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(packet.rssi > -70 ? .green : .secondary)
            }
            // 生パケット(パーサー作成時の解析材料)
            Text(packet.manufacturerHex)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                Button("フロントに割当") { tpms.assign(packet.id, to: .front) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("リアに割当") { tpms.assign(packet.id, to: .rear) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer()
                Text(packet.lastSeen, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    private func demoValueText(_ pos: WheelPosition) -> String {
        guard let r = tpms.readings[pos] else { return "-" }
        if r.isStale { return "信号ロスト" }
        return String(format: "%.2f bar / %.0f℃", r.pressureBar, r.temperatureC)
    }

    private func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }
}
