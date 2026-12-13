import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo

/// ScreenCaptureKit で仮想ディスプレイの中身を取り出す
final class ScreenCapturer: NSObject, SCStreamOutput, SCStreamDelegate {
    var onFrame: ((CVPixelBuffer) -> Void)?
    /// 画面収録の許可が無い（true）/ 取得できるようになった（false）。メインスレッドで呼ばれる
    var onPermissionChanged: ((Bool) -> Void)?

    private var stream: SCStream?
    private let queue = DispatchQueue(label: "linkdisplay.capture", qos: .userInteractive)
    private var displayID: CGDirectDisplayID = 0
    private var size = DisplaySize(width: 0, height: 0, hiDPI: true)
    private var fps = 30
    private var generation = 0          // stop/start のたびに増やし、古いリトライを無効にする
    private var warnedPermission = false

    func start(displayID: CGDirectDisplayID, size: DisplaySize, fps: Int) {
        stop()
        self.displayID = displayID
        self.size = size
        self.fps = fps
        attempt(0, generation: generation)
    }

    func stop() {
        generation += 1
        if let s = stream {
            stream = nil
            s.stopCapture { _ in }
        }
    }

    private func attempt(_ n: Int, generation gen: Int) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, error in
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                if let error {
                    self.onPermissionChanged?(!CGPreflightScreenCaptureAccess())
                    if !self.warnedPermission {
                        self.warnedPermission = true
                        print("""

                        ⚠️ 画面を取得できません: \(error.localizedDescription)
                           システム設定 › プライバシーとセキュリティ › 画面とシステムオーディオの録音（画面収録）で
                           LinkDisplay（ターミナルから起動した場合はターミナル）を許可し、アプリを再起動してください。

                        """)
                    }
                    self.retry(n, gen)
                    return
                }
                guard let display = content?.displays.first(where: { $0.displayID == self.displayID }) else {
                    // 作成直後はまだ一覧に出てこないことがある
                    self.retry(n, gen)
                    return
                }
                self.begin(display)
            }
        }
    }

    private func retry(_ n: Int, _ gen: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (n < 10 ? 0.5 : 3)) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.attempt(n + 1, generation: gen)
        }
    }

    private func begin(_ display: SCDisplay) {
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = size.pixelWidth
        cfg.height = size.pixelHeight
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = true
        cfg.queueDepth = 5
        cfg.colorSpaceName = CGColorSpace.sRGB

        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        } catch {
            print("⚠️ キャプチャ出力の追加に失敗: \(error.localizedDescription)")
            return
        }
        let size = self.size
        s.startCapture { [weak self] error in
            DispatchQueue.main.async {
                if let error {
                    print("⚠️ キャプチャ開始に失敗: \(error.localizedDescription)")
                    self?.onPermissionChanged?(!CGPreflightScreenCaptureAccess())
                } else {
                    print("✅ 画面キャプチャ開始 \(size.pixelWidth)x\(size.pixelHeight)px")
                    self?.warnedPermission = false
                    self?.onPermissionChanged?(false)
                }
            }
        }
        stream = s
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        // 画面に変化があったフレーム（.complete）だけを使う。静止中は .idle が来る
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw), status == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer
        else { return }
        onFrame?(pixelBuffer)
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream else { return }
            print("⚠️ キャプチャが停止しました: \(error.localizedDescription) — 再開します")
            let (id, size, fps) = (self.displayID, self.size, self.fps)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.start(displayID: id, size: size, fps: fps)
            }
        }
    }
}
