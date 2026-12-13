import AppKit

// 出力をすぐターミナルに流す
setvbuf(stdout, nil, _IOLBF, 0)

let config = Config.parse(Array(CommandLine.arguments.dropFirst()))

if let path = config.exportIconPath {
    guard let png = AppIcon.png(size: 1024, style: .mac) else { print("アイコンを作れませんでした"); exit(1) }
    do { try png.write(to: URL(fileURLWithPath: path)) } catch { print("\(error)"); exit(1) }
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // Dock には出さず、メニューバーだけに常駐
let delegate = AppDelegate(config: config)
app.delegate = delegate

// Ctrl+C でもきれいに終了（仮想ディスプレイを外す）
signal(SIGINT, SIG_IGN)
let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigint.setEventHandler {
    print("\n終了します")
    NSApp.terminate(nil)
}
sigint.resume()

app.run()
