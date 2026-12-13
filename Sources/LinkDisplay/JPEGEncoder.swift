import Foundation
import CoreImage
import CoreVideo
import ImageIO

/// フレームを JPEG にする。エンコードが追いつかないときは古いフレームを捨てて最新だけを処理する。
final class JPEGEncoder {
    var onJPEG: ((Data) -> Void)?

    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let queue = DispatchQueue(label: "linkdisplay.encode", qos: .userInteractive)
    private let lock = NSLock()
    private var busy = false
    private var pending: CVPixelBuffer?
    private let quality: Double

    init(quality: Double) {
        self.quality = quality
    }

    func submit(_ pixelBuffer: CVPixelBuffer) {
        lock.lock()
        if busy {
            pending = pixelBuffer
            lock.unlock()
            return
        }
        busy = true
        lock.unlock()
        queue.async { [weak self] in self?.run(first: pixelBuffer) }
    }

    private func run(first: CVPixelBuffer) {
        var next: CVPixelBuffer? = first
        while let pb = next {
            autoreleasepool {
                if let data = encode(pb) { onJPEG?(data) }
            }
            lock.lock()
            next = pending
            pending = nil
            if next == nil { busy = false }
            lock.unlock()
        }
    }

    private func encode(_ pb: CVPixelBuffer) -> Data? {
        let image = CIImage(cvPixelBuffer: pb)
        let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: image, colorSpace: colorSpace, options: [key: quality])
    }
}
