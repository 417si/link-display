import AppKit
import SwiftUI
import ServiceManagement

/// ウィンドウに表示する状態
final class AppState: ObservableObject {
    @Published var clients = 0
    @Published var displaySize: DisplaySize?
    @Published var fixedSize = false
    @Published var densityLabel = ""
    @Published var urls: [String] = []
    @Published var qrImage: NSImage?
    @Published var permissionMissing = false
    @Published var notice = ""

    /// Mac 側の表示倍率（1.0 = 実寸。大きいほど iPhone で大きく見える）
    @Published var zoom: Double {
        didSet {
            guard zoom != oldValue else { return }
            UserDefaults.standard.set(zoom, forKey: "zoom")
            onZoomChanged?(zoom)
        }
    }
    var onZoomChanged: ((Double) -> Void)?

    static let zoomChoices: [Double] = [1.0, 1.2, 1.4, 1.6, 1.8, 2.0]

    /// .app として起動しているときだけ「ログイン時に起動」が使える
    let canLaunchAtLogin = Bundle.main.bundlePath.hasSuffix(".app")
    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != oldValue, !updatingLogin else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                print("⚠️ ログイン項目の変更に失敗: \(error.localizedDescription)")
                updatingLogin = true
                launchAtLogin = oldValue
                updatingLogin = false
            }
        }
    }
    private var updatingLogin = false

    init() {
        let saved = UserDefaults.standard.double(forKey: "zoom")
        zoom = AppState.zoomChoices.contains(saved) ? saved : 1.0
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

struct MainView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // ヘッダー
            HStack(spacing: 12) {
                if let icon = AppIcon.nsImage(size: 128, style: .mac) {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 48, height: 48)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("LinkDisplay").font(.title2.bold())
                    HStack(spacing: 6) {
                        Circle().fill(state.clients > 0 ? Color.green : Color.secondary.opacity(0.5))
                            .frame(width: 8, height: 8)
                        Text(state.clients > 0 ? "iPhone に表示中（\(state.clients) 台）" : "iPhone の接続を待っています")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if state.permissionMissing {
                VStack(alignment: .leading, spacing: 8) {
                    Label("画面収録の許可が必要です", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    Text("システム設定で LinkDisplay をオンにして、LinkDisplay を開き直してください。"
                         + "一覧にすでにある場合は「−」で削除してから、もう一度許可してください。")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("画面収録の設定を開く…") {
                        CGRequestScreenCaptureAccess()
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            // 接続方法
            GroupBox {
                HStack(alignment: .top, spacing: 14) {
                    if let qr = state.qrImage {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 132, height: 132)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("iPhone のカメラで読み取るか、Safari で開いてください")
                            .font(.callout)
                        if state.urls.isEmpty {
                            Text("ネットワークに接続されていません").foregroundStyle(.red)
                        }
                        ForEach(state.urls, id: \.self) { u in
                            HStack(spacing: 6) {
                                Text(u)
                                    .font(.system(.callout, design: .monospaced))
                                    .textSelection(.enabled)
                                    .lineLimit(1)
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(u, forType: .string)
                                } label: { Image(systemName: "doc.on.doc") }
                                .buttonStyle(.borderless)
                                .help("コピー")
                            }
                        }
                        Text("開いたら 共有 › ホーム画面に追加 で、次からアプリとして使えます")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("iPhone で開く")
            }

            // 表示の大きさ
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    if state.fixedSize {
                        Text("--size で固定されています").foregroundStyle(.secondary)
                    } else {
                        Picker("", selection: $state.zoom) {
                            ForEach(AppState.zoomChoices, id: \.self) { z in
                                Text(z == 1.0 ? "実寸" : "\(Int((z * 100).rounded()))%").tag(z)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text("大きくするほど iPhone の文字が大きくなり、iPhone 側の解像度は下がります")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(sizeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !state.notice.isEmpty {
                        Text(state.notice)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("表示の大きさ")
            }

            if state.canLaunchAtLogin {
                Toggle("Mac にログインしたら自動で起動", isOn: $state.launchAtLogin)
            }

            HStack {
                Button("ディスプレイ設定を開く…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Spacer()
                Button("終了") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            Text("ウィンドウを閉じても、メニューバーのアイコンから使い続けられます")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 480)
    }

    private var sizeText: String {
        guard let s = state.displaySize else { return "仮想ディスプレイ: iPhone の接続待ち" }
        var t = "仮想ディスプレイ: \(s.width)×\(s.height)pt" + (s.hiDPI ? "（Retina）" : "")
        if !state.densityLabel.isEmpty && !state.fixedSize { t += "\n基準: \(state.densityLabel)" }
        return t
    }
}
