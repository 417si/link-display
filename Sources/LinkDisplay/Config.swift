import Foundation

/// 仮想ディスプレイの大きさ
struct DisplaySize: Equatable {
    var width: Int     // 論理サイズ（ポイント）
    var height: Int
    var hiDPI: Bool

    var pixelWidth: Int { hiDPI ? width * 2 : width }
    var pixelHeight: Int { hiDPI ? height * 2 : height }

    var description: String {
        "\(width)x\(height)pt" + (hiDPI ? "（Retina \(pixelWidth)x\(pixelHeight)px）" : "")
    }

    /// 縦横それぞれ 3% 未満の違いなら「ほぼ同じ」とみなす（Safari のツールバー出入りなどで揺れないように）
    func isClose(to other: DisplaySize) -> Bool {
        hiDPI == other.hiDPI
            && abs(Double(width - other.width)) / Double(max(other.width, 1)) < 0.03
            && abs(Double(height - other.height)) / Double(max(other.height, 1)) < 0.03
    }

    /// 仮想ディスプレイの上限（実ピクセル）
    static let maxPixels = 4096
}

/// 起動オプション
struct Config {
    /// 指定されたら実寸合わせをせず、このサイズで固定
    var fixedSize: (width: Int, height: Int)?
    var hiDPI = true
    var fps = 30
    var quality = 0.7         // JPEG 品質 0.1〜1.0
    var port: UInt16 = 8000   // HTTP。WebSocket は port + 1
    var exportIconPath: String?   // make-app.sh 用: アイコン PNG を書き出して終了

    var wsPort: UInt16 { port + 1 }

    static let usage = """
    使い方: LinkDisplay [オプション]

      既定では、iPhone が接続したときにその画面の物理サイズを測り、
      Mac の画面と同じ縮尺（1cm が 1cm に見える大きさ）の仮想ディスプレイを作ります。
      iPhone を回転させると縦横も自動で切り替わります。

      --size <幅>x<高さ>   実寸合わせをせず、論理サイズ（ポイント）を固定  例) 1000x462
      --no-hidpi           Retina(HiDPI) を使わない（軽くなるが文字が粗くなる）
      --fps <数>           最大フレームレート 既定: 30
      --quality <0.1-1.0>  JPEG 品質 既定: 0.7
      --port <番号>        HTTP ポート 既定: 8000（WebSocket は +1）
      -h, --help           このヘルプ
    """

    static func parse(_ args: [String]) -> Config {
        var c = Config()
        var i = 0
        func next() -> String? {
            i += 1
            return i < args.count ? args[i] : nil
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--size":
                let v = next() ?? ""
                let parts = v.lowercased().split(separator: "x").compactMap { Int($0) }
                if parts.count == 2, parts[0] >= 200, parts[1] >= 200,
                   parts[0] * 2 <= DisplaySize.maxPixels, parts[1] * 2 <= DisplaySize.maxPixels {
                    c.fixedSize = (parts[0], parts[1])
                } else { fail("--size の形式が不正です: \(v)") }
            case "--no-hidpi": c.hiDPI = false
            case "--fps":
                if let v = next(), let n = Int(v), (1...60).contains(n) { c.fps = n } else { fail("--fps は 1〜60") }
            case "--quality":
                if let v = next(), let q = Double(v), (0.1...1.0).contains(q) { c.quality = q } else { fail("--quality は 0.1〜1.0") }
            case "--port":
                if let v = next(), let p = UInt16(v), p > 0, p < 65535 { c.port = p } else { fail("--port が不正です") }
            case "--export-icon":
                c.exportIconPath = next()
            case "-h", "--help":
                print(usage); exit(0)
            default:
                // Finder / open から起動されたときに付く引数（-psn_... 等）は無視
                if !a.hasPrefix("-psn") && !a.hasPrefix("-NS") && !a.hasPrefix("-Apple") {
                    print("不明なオプション: \(a)")
                }
            }
            i += 1
        }
        return c
    }

    private static func fail(_ msg: String) -> Never {
        print(msg); print(usage); exit(1)
    }
}

/// iPhone から送られてくる画面情報
struct ClientScreenInfo: Decodable {
    let width: Double        // 表示に使える領域（CSS px ≒ iOS のポイント）
    let height: Double
    let ptPerInch: Double    // その端末の 1 インチあたりのポイント数（機種から推定）
    let scale: Double        // ユーザーの微調整（1.0 = 実寸）
}
