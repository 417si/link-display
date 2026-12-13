import Foundation
import CoreImage
import CoreGraphics
import AppKit
import SystemConfiguration

enum NetUtil {
    /// Bonjour 名（例: MacBook-Pro.local）。IP が変わっても同じ URL で開ける
    static func bonjourHostName() -> String? {
        guard let cf = SCDynamicStoreCopyLocalHostName(nil) else { return nil }
        let name = cf as String
        guard !name.isEmpty else { return nil }
        return "\(name).local"
    }

    /// Mac の LAN 側 IPv4 アドレス（Wi-Fi / 有線 / iPhone の USB テザリングなど）
    static func localIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard let sa = ptr.pointee.ifa_addr,
                  sa.pointee.sa_family == UInt8(AF_INET),
                  (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING),
                  (flags & IFF_LOOPBACK) == 0
            else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if !ip.hasPrefix("169.254.") && !result.contains(ip) { result.append(ip) }
            }
        }
        return result
    }
}

enum QRCode {
    private static func ciImage(_ text: String) -> CIImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("L", forKey: "inputCorrectionLevel")
        return f.outputImage
    }

    /// メニューに表示する QR 画像
    static func nsImage(_ text: String, scale: CGFloat = 5) -> NSImage? {
        guard let img = ciImage(text) else { return nil }
        let scaled = img.samplingNearest().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }

    /// ターミナルに QR を表示（iPhone のカメラで読むとすぐ開ける）
    static func printToTerminal(_ text: String) {
        guard let img = ciImage(text),
              let cg = CIContext().createCGImage(img, from: img.extent) else { return }
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 255, count: w * h)
        let ok: Bool = pixels.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return }

        let dark = "\u{1B}[40m  ", light = "\u{1B}[47m  ", reset = "\u{1B}[0m"
        let border = 2
        for y in -border..<(h + border) {
            var line = "  "
            for x in -border..<(w + border) {
                let isDark = x >= 0 && x < w && y >= 0 && y < h && pixels[y * w + x] < 128
                line += isDark ? dark : light
            }
            print(line + reset)
        }
    }
}

/// LinkDisplay のアイコン（デザイン案 06-a「Corner」・黒背景）。
/// 画面の角に iPhone が収まる形を、24 単位のグリッドで定義している。
enum AppIcon {
    enum Style {
        case mac   // macOS 用：角丸の正方形＋余白と影（Dock / Launchpad / Finder）
        case ios   // iPhone のホーム画面用：全面塗り（角丸は iOS がかける）
    }

    static let background = CGColor(srgbRed: 0x11 / 255.0, green: 0x11 / 255.0, blue: 0x11 / 255.0, alpha: 1)
    static let foreground = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    /// グリフの線（24x24 グリッド・y 下向き）
    private static func glyph24() -> CGPath {
        let p = CGMutablePath()
        // 画面：右下の角が欠けた角丸の枠
        p.move(to: CGPoint(x: 13, y: 17))
        p.addArc(tangent1End: CGPoint(x: 3, y: 17), tangent2End: CGPoint(x: 3, y: 5), radius: 1.6)
        p.addArc(tangent1End: CGPoint(x: 3, y: 5), tangent2End: CGPoint(x: 19, y: 5), radius: 1.6)
        p.addArc(tangent1End: CGPoint(x: 19, y: 5), tangent2End: CGPoint(x: 19, y: 17), radius: 1.6)
        p.addLine(to: CGPoint(x: 19, y: 10))
        // iPhone：欠けた角に収まる縦長の角丸
        p.addRoundedRect(in: CGRect(x: 15, y: 12.5, width: 6, height: 8), cornerWidth: 1.2, cornerHeight: 1.2)
        return p
    }

    /// rect（y 上向きの座標系）いっぱいに 24 グリッドのグリフを描く
    static func drawGlyph(in ctx: CGContext, rect: CGRect, color: CGColor, lineWidth: CGFloat) {
        let k = rect.width / 24
        var t = CGAffineTransform(translationX: rect.minX, y: rect.maxY).scaledBy(x: k, y: -k)
        guard let path = glyph24().copy(using: &t) else { return }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth * k)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func cgImage(size: Int, style: Style) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let s = CGFloat(size)
        let tile: CGRect
        switch style {
        case .ios:
            tile = CGRect(x: 0, y: 0, width: s, height: s)
            ctx.setFillColor(background)
            ctx.fill(tile)
        case .mac:
            // Apple のアイコングリッド：1024 のうち 824 の角丸正方形
            let inset = s * 100 / 1024
            tile = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
            let radius = tile.width * 0.2237
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -s * 10 / 1024), blur: s * 24 / 1024,
                          color: CGColor(gray: 0, alpha: 0.35))
            ctx.addPath(CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.setFillColor(background)
            ctx.fillPath()
            ctx.restoreGState()
        }
        // グリフはタイルの 61%（デザイン案と同じ比率）
        let g = tile.width * 0.61
        let glyphRect = CGRect(x: tile.midX - g / 2, y: tile.midY - g / 2, width: g, height: g)
        drawGlyph(in: ctx, rect: glyphRect, color: foreground, lineWidth: 1.6)
        return ctx.makeImage()
    }

    static func png(size: Int, style: Style) -> Data? {
        guard let cg = cgImage(size: size, style: style) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    static func nsImage(size: Int, style: Style) -> NSImage? {
        guard let cg = cgImage(size: size, style: style) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
    }

    /// メニューバー用（テンプレート画像：ライト / ダークで自動的に黒・白になる）
    static func menuBarImage() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            drawGlyph(in: ctx, rect: rect, color: CGColor(gray: 0, alpha: 1), lineWidth: 1.8)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "LinkDisplay"
        return img
    }
}
