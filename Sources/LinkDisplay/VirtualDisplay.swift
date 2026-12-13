import Foundation
import CoreGraphics
import CGVirtualDisplayBridge

/// macOS に「本物のディスプレイ」として認識される仮想ディスプレイ。
/// このオブジェクトが解放される（またはプロセスが終了する）とディスプレイは消える。
///
/// macOS は小さすぎる解像度を受け付けないことがある。そこで「目標サイズ」と、
/// 縦横比を保ったまま少しずつ大きくした候補をまとめて登録し、
/// 実際に受け付けられた中でいちばん小さい（＝ iPhone で大きく見える）ものを選ぶ。
final class VirtualDisplay {
    private let display: CGVirtualDisplay
    let target: DisplaySize

    var displayID: CGDirectDisplayID { display.displayID }

    private static let queue = DispatchQueue(label: "linkdisplay.virtualdisplay", qos: .userInitiated)

    /// 目標に対する拡大率の候補
    private static let factors: [Double] = [1.0, 1.1, 1.2, 1.32, 1.45, 1.6, 1.76, 1.94, 2.13, 2.35, 2.6, 2.9, 3.2]

    init?(size: DisplaySize, physicalMillimeters: CGSize) {
        target = size

        // 候補のサイズ（偶数に丸め、上限内のものだけ）
        let scale = size.hiDPI ? 2 : 1
        var candidates: [(w: Int, h: Int)] = []
        for f in Self.factors {
            let w = Int((Double(size.width) * f).rounded()) & ~1
            let h = Int((Double(size.height) * f).rounded()) & ~1
            if w * scale <= DisplaySize.maxPixels, h * scale <= DisplaySize.maxPixels,
               !candidates.contains(where: { $0.w == w && $0.h == h }) {
                candidates.append((w, h))
            }
        }
        if candidates.isEmpty { candidates = [(size.width, size.height)] }
        let largest = candidates.last!

        let desc = CGVirtualDisplayDescriptor()
        // 仮想ディスプレイは解像度の切り替え時にこのキューで応答する。
        // メインスレッドにすると、メインスレッドから切り替えを頼んだときに応答できず失敗する
        desc.setDispatchQueue(Self.queue)
        desc.name = "LinkDisplay (iPhone)"
        desc.maxPixelsWide = UInt32(largest.w * scale)
        desc.maxPixelsHigh = UInt32(largest.h * scale)
        desc.sizeInMillimeters = physicalMillimeters
        // 同じ ID にしておくと、macOS が配置（Mac の右側など）を覚えていてくれる
        desc.vendorID = 0x4C44   // "LD"
        desc.productID = 0x0001
        desc.serialNum = 0x0001
        desc.terminationHandler = { _, _ in
            print("⚠️ 仮想ディスプレイがシステムによって終了されました")
        }

        guard let d = CGVirtualDisplay(descriptor: desc) else { return nil }
        display = d

        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = size.hiDPI ? 1 : 0
        var modes: [CGVirtualDisplayMode] = []
        // 先頭が既定のモードになるので、目標（いちばん小さいもの）を先頭にする
        for c in candidates {
            modes.append(CGVirtualDisplayMode(width: UInt32(c.w), height: UInt32(c.h), refreshRate: 60))
        }
        if size.hiDPI {
            // Retina 用に実ピクセルのモードも登録（macOS がこれの半分を「Retina のモード」として作る）
            for c in candidates {
                modes.append(CGVirtualDisplayMode(width: UInt32(c.w * 2), height: UInt32(c.h * 2), refreshRate: 60))
            }
        }
        settings.modes = modes
        guard d.apply(settings) else { return nil }
    }

    /// 受け付けられたモードの中から、目標にいちばん近い（目標以上で最小の）ものに切り替える。
    /// まだシステムに登録されていなければ nil。
    func selectBestMode() -> DisplaySize? {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let all = CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode], !all.isEmpty else {
            return nil
        }
        let aspect = Double(target.width) / Double(target.height)
        let usable = all.filter {
            $0.height > 0
                && abs(Double($0.width) / Double($0.height) - aspect) / aspect < 0.03
                && Double($0.width) >= Double(target.width) * 0.98
        }
        // 小さい順。同じ大きさなら Retina を優先（Retina を使わない設定なら等倍を優先）
        let sorted = usable.sorted { a, b in
            if a.width != b.width { return a.width < b.width }
            let ar = a.pixelWidth > a.width, br = b.pixelWidth > b.width
            return target.hiDPI ? (ar && !br) : (!ar && br)
        }
        var failures = 0
        for mode in sorted {
            if isCurrent(mode) {
                return DisplaySize(width: mode.width, height: mode.height, hiDPI: mode.pixelWidth > mode.width)
            }
            let err = configure(mode)
            if err == .success {
                return DisplaySize(width: mode.width, height: mode.height, hiDPI: mode.pixelWidth > mode.width)
            }
            failures += 1
            if failures <= 2 {
                print("  ⚠️ \(mode.width)x\(mode.height)\(mode.pixelWidth > mode.width ? "@2x" : "") への切り替えに失敗（CGError \(err.rawValue)）")
            }
        }
        return nil
    }

    /// 診断用：macOS が受け付けたモードの一覧
    func availableModesDescription() -> String {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let all = CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode] else { return "（なし）" }
        let list = all.map { "\($0.width)x\($0.height)" + ($0.pixelWidth > $0.width ? "@2x" : "") }
        return list.isEmpty ? "（なし）" : list.joined(separator: ", ")
    }

    private func isCurrent(_ mode: CGDisplayMode) -> Bool {
        guard let cur = CGDisplayCopyDisplayMode(displayID) else { return false }
        return cur.width == mode.width && cur.height == mode.height && cur.pixelWidth == mode.pixelWidth
    }

    /// メインスレッド以外から呼ぶこと
    private func configure(_ mode: CGDisplayMode) -> CGError {
        var cfg: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&cfg)
        guard begin == .success else { return begin }
        let set = CGConfigureDisplayWithDisplayMode(cfg, displayID, mode, nil)
        guard set == .success else {
            CGCancelDisplayConfiguration(cfg)
            return set
        }
        return CGCompleteDisplayConfiguration(cfg, .forSession)
    }

    /// 今のモード（ユーザーがシステム設定で変えた場合も含む）
    var currentMode: DisplaySize? {
        guard let m = CGDisplayCopyDisplayMode(displayID) else { return nil }
        return DisplaySize(width: m.width, height: m.height, hiDPI: m.pixelWidth > m.width)
    }
}

/// Mac 側の「基準ディスプレイ」が 1mm あたり何ポイントか
enum MacScreen {
    struct Density {
        let pointsPerMillimeter: Double
        let label: String
    }

    static func density(excluding excluded: CGDirectDisplayID?) -> Density {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let candidates = ids.prefix(Int(count)).filter { $0 != excluded }

        let main = CGMainDisplayID()
        let id: CGDirectDisplayID
        if candidates.contains(main) {
            id = main
        } else if let builtin = candidates.first(where: { CGDisplayIsBuiltin($0) != 0 }) {
            id = builtin
        } else {
            id = candidates.first ?? main
        }

        let mm = CGDisplayScreenSize(id)          // 物理サイズ (mm)
        let pt = CGDisplayBounds(id).size          // 現在の解像度（ポイント）
        let name = CGDisplayIsBuiltin(id) != 0 ? "内蔵ディスプレイ" : "メインディスプレイ"
        if mm.width > 50, pt.width > 0 {
            let r = Double(pt.width / mm.width)
            if (2.0...12.0).contains(r) {
                let label = "\(name) \(Int(pt.width))x\(Int(pt.height))pt / "
                    + "\(Int(mm.width.rounded()))x\(Int(mm.height.rounded()))mm"
                return Density(pointsPerMillimeter: r, label: label)
            }
        }
        // 物理サイズが取れないモニタ向けの目安（一般的な Mac の画面 ≒ 127pt/inch）
        return Density(pointsPerMillimeter: 5.0, label: "\(name)（物理サイズ不明のため推定値）")
    }
}
