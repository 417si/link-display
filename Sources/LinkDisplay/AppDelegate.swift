import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let config: Config
    private let state = AppState()

    private var virtualDisplay: VirtualDisplay?
    private var currentSize: DisplaySize?      // 目標サイズ
    private var generation = 0                 // サイズ変更のたびに増やし、古い遅延処理を無効にする
    private var pendingWork: DispatchWorkItem?
    private var lastInfo: ClientScreenInfo?
    private var lastScale = 1.0
    private var lastDensityLabel = ""

    private let capturer = ScreenCapturer()
    private var encoder: JPEGEncoder?
    private var server: StreamServer?

    private var statusItem: NSStatusItem?
    private var clientsItem: NSMenuItem?
    private var sizeItem: NSMenuItem?
    private var window: NSWindow?
    private var urls: [String] = []

    init(config: Config) {
        self.config = config
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let host = NetUtil.bonjourHostName() { urls.append("http://\(host):\(config.port)/") }
        urls += NetUtil.localIPv4Addresses().map { "http://\($0):\(config.port)/" }
        state.urls = urls
        state.qrImage = urls.first.flatMap { QRCode.nsImage($0, scale: 6) }
        state.fixedSize = config.fixedSize != nil
        state.onZoomChanged = { [weak self] _ in self?.reapply() }

        setupMainMenu()
        // ターミナルから起動したときも Dock に同じアイコンを出す
        if let icon = AppIcon.nsImage(size: 512, style: .mac) { NSApp.applicationIconImage = icon }

        // 1. サーバーを起動（Web アプリ一式を配信）
        var resources: [String: StreamServer.Resource] = [:]
        let page = StreamServer.Resource(type: "text/html; charset=utf-8",
                                         body: Data(WebPage.html(wsPort: config.wsPort, homeURL: urls.first ?? "").utf8))
        resources["/"] = page
        resources["/index.html"] = page
        resources["/manifest.json"] = StreamServer.Resource(type: "application/manifest+json",
                                                            body: Data(WebPage.manifest.utf8))
        if let icon = AppIcon.png(size: 180, style: .ios) {
            let r = StreamServer.Resource(type: "image/png", body: icon)
            resources["/apple-touch-icon.png"] = r
            resources["/apple-touch-icon-precomposed.png"] = r
        }
        if let icon = AppIcon.png(size: 512, style: .ios) {
            resources["/icon-512.png"] = StreamServer.Resource(type: "image/png", body: icon)
        }

        let server = StreamServer(httpPort: config.port, wsPort: config.wsPort, resources: resources)
        do {
            try server.start()
        } catch {
            fail("サーバーを起動できません（ポート \(config.port) / \(config.wsPort) が使用中かもしれません。"
                 + "LinkDisplay がすでに起動していないか確認してください）: \(error)")
            return
        }
        server.onClientCountChanged = { [weak self] n in
            self?.state.clients = n
            self?.clientsItem?.title = n == 0 ? "iPhone: 未接続" : "iPhone: \(n) 台接続中"
        }
        server.onScreenInfo = { [weak self] info in self?.handle(info) }
        self.server = server

        // 2. キャプチャ → JPEG → 配信 をつなぐ
        let encoder = JPEGEncoder(quality: config.quality)
        encoder.onJPEG = { [weak server] data in server?.broadcast(data) }
        capturer.onFrame = { [weak encoder] pb in encoder?.submit(pb) }
        capturer.onPermissionChanged = { [weak self] missing in
            guard let self, self.state.permissionMissing != missing else { return }
            self.state.permissionMissing = missing
            self.broadcastStatus()
        }
        self.encoder = encoder

        // 3. サイズ固定ならすぐ作る。実寸合わせなら iPhone の接続を待つ
        if let fixed = config.fixedSize {
            let size = DisplaySize(width: fixed.width, height: fixed.height, hiDPI: config.hiDPI)
            let mm = CGSize(width: Double(size.width) / 5.0, height: Double(size.height) / 5.0)
            apply(size, physicalMillimeters: mm)
        }

        // ユーザーがシステム設定で解像度を変えたときもキャプチャを合わせる
        CGDisplayRegisterReconfigurationCallback({ _, flags, userInfo in
            guard let userInfo, flags.contains(.setModeFlag) else { return }
            let me = Unmanaged<AppDelegate>.fromOpaque(userInfo).takeUnretainedValue()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { me.syncCaptureWithCurrentMode() }
        }, Unmanaged.passUnretained(self).toOpaque())

        printBanner()
        setupStatusItem()
        showWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        capturer.stop()
        virtualDisplay = nil
    }

    /// Finder や Dock からもう一度開かれたらウィンドウを出す
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    // MARK: - 実寸合わせ

    /// iPhone の画面情報から、Mac と同じ縮尺になる仮想ディスプレイのサイズを決める
    private func handle(_ info: ClientScreenInfo, force: Bool = false) {
        guard config.fixedSize == nil else { return }
        lastInfo = info

        let mac = MacScreen.density(excluding: virtualDisplay?.displayID)
        // iPhone 側の調整 × Mac 側の倍率（倍率が大きいほどポイント数を減らす＝大きく見える）
        let scale = info.scale / state.zoom
        // iPhone の表示領域の物理サイズ (mm)
        let wmm = info.width / info.ptPerInch * 25.4
        let hmm = info.height / info.ptPerInch * 25.4
        // Mac の画面で同じ物理サイズになるポイント数
        let maxPt = Double(DisplaySize.maxPixels / (config.hiDPI ? 2 : 1))
        func pt(_ mm: Double) -> Int {
            let v = (mm * mac.pointsPerMillimeter * scale).rounded()
            return Int(min(max(v, 200), maxPt)) & ~1   // 偶数に
        }
        let size = DisplaySize(width: pt(wmm), height: pt(hmm), hiDPI: config.hiDPI)

        if !force, let cur = currentSize, size.isClose(to: cur), abs(scale - lastScale) < 0.001 { return }
        lastScale = scale
        lastDensityLabel = mac.label
        state.densityLabel = mac.label

        let r = { (v: Double) in Int(v.rounded()) }
        print("📐 iPhone の表示領域 \(r(info.width))x\(r(info.height))pt ≒ \(r(wmm))x\(r(hmm))mm"
              + " → 仮想ディスプレイ \(size.width)x\(size.height)pt")
        let zoomNote = abs(1 / scale - 1) > 0.001 ? "・表示倍率 \(r(100 / scale))%" : "・実寸"
        print("   （基準: \(mac.label)\(zoomNote)）")

        // 回転中などに何度も作り直さないよう、少し待ってから反映
        pendingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.apply(size, physicalMillimeters: CGSize(width: wmm, height: hmm))
        }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (virtualDisplay == nil ? 0 : 0.6), execute: work)
    }

    /// Mac 側の倍率が変わったとき
    private func reapply() {
        if let info = lastInfo { handle(info, force: true) }
    }

    private func apply(_ size: DisplaySize, physicalMillimeters mm: CGSize) {
        guard size != currentSize else { return }
        // すでに macOS が受け付ける最小のサイズで動いていて、さらに小さくしようとしているなら作り直さない
        if let vd = virtualDisplay, let cap = capturingSize, cap.width > vd.target.width,
           size.hiDPI == vd.target.hiDPI, size.width < cap.width,
           abs(Double(size.width) / Double(size.height) - Double(cap.width) / Double(cap.height)) < 0.03 {
            currentSize = size
            print("ℹ️ macOS がこれより小さい解像度を受け付けないため、\(cap.width)x\(cap.height)pt のままにします")
            broadcastStatus()
            return
        }
        generation += 1
        currentSize = size
        // 解像度の候補や物理サイズはディスプレイ作成時にしか決められないので、作り直す
        recreate(size, mm: mm, gen: generation)
    }

    /// 仮想ディスプレイを作る（または作り直す）
    private func recreate(_ size: DisplaySize, mm: CGSize, gen: Int) {
        let hadDisplay = virtualDisplay != nil
        capturingSize = nil      // 作り直し中はシステム設定の変更通知に反応しない
        capturer.stop()
        virtualDisplay = nil
        server?.clearLastFrame()

        DispatchQueue.main.asyncAfter(deadline: .now() + (hadDisplay ? 0.6 : 0)) { [weak self] in
            guard let self, gen == self.generation else { return }
            guard let vd = VirtualDisplay(size: size, physicalMillimeters: mm) else {
                self.fail("仮想ディスプレイを作成できませんでした（この macOS では CGVirtualDisplay が使えない可能性があります）")
                return
            }
            self.virtualDisplay = vd
            print("🖥  仮想ディスプレイを作成: 目標 \(size.width)x\(size.height)pt（ID \(vd.displayID)）")
            self.selectModeWithRetry(vd, gen: gen, attempt: 0)
        }
    }

    /// システムにディスプレイが登録されるまで待ちながら、いちばん目標に近いモードに切り替える
    private func selectModeWithRetry(_ vd: VirtualDisplay, gen: Int, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, gen == self.generation, self.virtualDisplay === vd else { return }
            // 解像度の切り替えはメインスレッド以外で行う（仮想ディスプレイの応答を妨げないため）
            DispatchQueue.global(qos: .userInitiated).async {
                let actual = vd.selectBestMode()
                DispatchQueue.main.async {
                    guard gen == self.generation, self.virtualDisplay === vd else { return }
                    self.finishSelect(vd, actual, gen: gen, attempt: attempt)
                }
            }
        }
    }

    private func finishSelect(_ vd: VirtualDisplay, _ actual: DisplaySize?, gen: Int, attempt: Int) {
        if let actual {
                if actual.width > vd.target.width + 2 {
                    let pct = Int((Double(vd.target.width) / Double(actual.width) * 100).rounded())
                    print("  ℹ️ \(vd.target.width)x\(vd.target.height)pt に切り替えられなかったため、"
                          + "\(actual.width)x\(actual.height)pt を使います（目標の約 \(pct)% の大きさ）")
                    print("     受け付けられたモード: \(vd.availableModesDescription())")
                }
                // 切り替え直後は反映に少し時間がかかる
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    guard gen == self.generation, self.virtualDisplay === vd else { return }
                    self.startCapture(vd, vd.currentMode ?? actual)
                }
                return
            }
            if attempt < 10 {
                self.selectModeWithRetry(vd, gen: gen, attempt: attempt + 1)
                return
            }
            print("  ⚠️ 使えるモードが見つかりませんでした。受け付けられたモード: \(vd.availableModesDescription())")
            if let cur = vd.currentMode { self.startCapture(vd, cur) }
    }

    /// 実際のモードに合わせてキャプチャを（再）開始
    private var capturingSize: DisplaySize?
    private func startCapture(_ vd: VirtualDisplay, _ actual: DisplaySize) {
        capturingSize = actual
        let mode = actual.hiDPI ? "Retina \(actual.pixelWidth)x\(actual.pixelHeight)px" : "等倍（Retina なし）"
        print("🖥  仮想ディスプレイ: \(actual.width)x\(actual.height)pt・\(mode)")
        capturer.start(displayID: vd.displayID, size: actual, fps: config.fps)
        state.displaySize = actual
        if actual.width > vd.target.width + 2 {
            let pct = Int((Double(vd.target.width) / Double(actual.width) * 100).rounded())
            state.notice = "macOS の制限で、これより小さい解像度にできません（目標の約 \(pct)% の大きさで表示中）"
        } else {
            state.notice = ""
        }
        updateSizeMenu()
        broadcastStatus()
    }

    private func syncCaptureWithCurrentMode() {
        guard let vd = virtualDisplay, let cap = capturingSize, let now = vd.currentMode, now != cap else { return }
        startCapture(vd, now)
    }

    private func broadcastStatus() {
        var obj: [String: Any] = ["type": "status",
                                  "mode": config.fixedSize == nil ? "auto" : "fixed",
                                  "mac": lastDensityLabel,
                                  "macZoom": state.zoom,
                                  "capture": state.permissionMissing ? "denied" : "ok",
                                  "notice": state.notice]
        if let size = capturingSize {
            obj["width"] = size.width
            obj["height"] = size.height
        }
        if let data = try? JSONSerialization.data(withJSONObject: obj),
           let json = String(data: data, encoding: .utf8) {
            server?.broadcastStatus(json)
        }
    }

    // MARK: - ウィンドウ

    @objc func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 500),
                             styleMask: [.titled, .closable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "LinkDisplay"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: MainView(state: state))
            w.setContentSize(w.contentView?.fittingSize ?? NSSize(width: 480, height: 500))
            w.center()
            w.delegate = self
            window = w
        }
        // ウィンドウを出している間は Dock にも表示する
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        // 閉じたらメニューバーだけに戻る
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }

    private func setupMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "LinkDisplay を隠す", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "LinkDisplay を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let winItem = NSMenuItem()
        let winMenu = NSMenu(title: "ウインドウ")
        winMenu.addItem(withTitle: "閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenu.addItem(withTitle: "しまう", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winItem.submenu = winMenu
        main.addItem(winItem)

        NSApp.mainMenu = main
    }

    // MARK: - ターミナル表示

    private func printBanner() {
        print("")
        print("──────────────────────────────────────────────")
        print(" LinkDisplay")
        print("")
        if urls.isEmpty {
            print(" ⚠️ ネットワークが見つかりません。Mac と iPhone を同じ Wi-Fi に接続してください")
        } else {
            print(" iPhone の Safari で開いてください（同じ Wi-Fi で）:")
            for (i, u) in urls.enumerated() { print("   \(i == 0 ? "👉" : "  ") \(u)") }
            print("")
            print(" またはカメラでこの QR を読み取り:")
            QRCode.printToTerminal(urls[0])
        }
        print("")
        print(" ・終了: Ctrl+C、ウィンドウの「終了」、またはメニューバーのアイコン › 終了")
        print("──────────────────────────────────────────────")
        print("")
    }

    // MARK: - メニューバー

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = AppIcon.menuBarImage()

        let menu = NSMenu()
        let open = NSMenuItem(title: "LinkDisplay を開く", action: #selector(showWindow), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())

        let clients = NSMenuItem(title: "iPhone: 未接続", action: nil, keyEquivalent: "")
        clients.isEnabled = false
        menu.addItem(clients)
        clientsItem = clients

        let sizeMI = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        sizeMI.isEnabled = false
        menu.addItem(sizeMI)
        sizeItem = sizeMI
        updateSizeMenu()

        if config.fixedSize == nil {
            let zoomItem = NSMenuItem(title: "表示の大きさ", action: nil, keyEquivalent: "")
            let zoomMenu = NSMenu()
            for z in AppState.zoomChoices {
                let mi = NSMenuItem(title: z == 1.0 ? "実寸" : "\(Int((z * 100).rounded()))%",
                                    action: #selector(selectZoom(_:)), keyEquivalent: "")
                mi.representedObject = z
                mi.target = self
                zoomMenu.addItem(mi)
            }
            zoomMenu.delegate = self
            zoomItem.submenu = zoomMenu
            menu.addItem(zoomItem)
        }
        menu.addItem(.separator())

        for u in urls {
            let mi = NSMenuItem(title: "\(u) をコピー", action: #selector(copyURL(_:)), keyEquivalent: "")
            mi.representedObject = u
            mi.target = self
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        let disp = NSMenuItem(title: "ディスプレイ設定を開く…", action: #selector(openDisplaySettings), keyEquivalent: "")
        disp.target = self
        menu.addItem(disp)
        let quit = NSMenuItem(title: "終了", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
    }

    private func updateSizeMenu() {
        if let s = state.displaySize {
            sizeItem?.title = "ディスプレイ: \(s.width)x\(s.height)pt" + (s.hiDPI ? "（Retina）" : "")
        } else {
            sizeItem?.title = "ディスプレイ: iPhone の接続待ち"
        }
    }

    @objc private func selectZoom(_ sender: NSMenuItem) {
        if let z = sender.representedObject as? Double { state.zoom = z }
    }

    @objc private func copyURL(_ sender: NSMenuItem) {
        guard let u = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(u, forType: .string)
    }

    @objc private func openDisplaySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func fail(_ message: String) {
        print("❌ \(message)")
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "LinkDisplay"
        alert.informativeText = message
        alert.runModal()
        NSApp.terminate(nil)
    }
}

extension AppDelegate: NSMenuDelegate {
    /// 「表示の大きさ」メニューを開くとき、今の倍率にチェックを付ける
    func menuWillOpen(_ menu: NSMenu) {
        for item in menu.items {
            if let z = item.representedObject as? Double {
                item.state = abs(z - state.zoom) < 0.001 ? .on : .off
            }
        }
    }
}
