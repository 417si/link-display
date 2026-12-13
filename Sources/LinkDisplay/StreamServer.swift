import Foundation
import Network

/// HTTP（Web アプリの配信）と WebSocket（フレーム配信・画面情報の受信）のサーバー
final class StreamServer {
    /// iPhone の接続台数が変わった（メインスレッドで呼ばれる）
    var onClientCountChanged: ((Int) -> Void)?
    /// iPhone から画面情報が届いた（メインスレッドで呼ばれる）
    var onScreenInfo: ((ClientScreenInfo) -> Void)?

    struct Resource {
        let type: String
        let body: Data
    }

    private let queue = DispatchQueue(label: "linkdisplay.net", qos: .userInteractive)
    private let httpPort: UInt16
    private let wsPort: UInt16
    private let resources: [String: Resource]
    private var httpListener: NWListener?
    private var wsListener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var lastFrame: Data?
    private var lastStatus: String?

    init(httpPort: UInt16, wsPort: UInt16, resources: [String: Resource]) {
        self.httpPort = httpPort
        self.wsPort = wsPort
        self.resources = resources
    }

    func start() throws {
        // --- HTTP ---
        let httpParams = NWParameters.tcp
        httpParams.allowLocalEndpointReuse = true
        let http = try NWListener(using: httpParams, on: NWEndpoint.Port(rawValue: httpPort)!)
        http.newConnectionHandler = { [weak self] conn in self?.handleHTTP(conn) }
        http.stateUpdateHandler = { state in
            if case .failed(let e) = state { print("⚠️ HTTP サーバーエラー: \(e)") }
        }
        http.start(queue: queue)
        httpListener = http

        // --- WebSocket ---
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let wsParams = NWParameters(tls: nil, tcp: tcp)
        wsParams.allowLocalEndpointReuse = true
        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 1024 * 1024
        wsParams.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        let ws = try NWListener(using: wsParams, on: NWEndpoint.Port(rawValue: wsPort)!)
        ws.newConnectionHandler = { [weak self] conn in self?.handleWebSocket(conn) }
        ws.stateUpdateHandler = { state in
            if case .failed(let e) = state { print("⚠️ WebSocket サーバーエラー: \(e)") }
        }
        ws.start(queue: queue)
        wsListener = ws
    }

    /// 新しいフレームを全クライアントへ
    func broadcast(_ jpeg: Data) {
        queue.async {
            self.lastFrame = jpeg
            for c in self.clients.values { c.offer(jpeg) }
        }
    }

    /// 状態（JSON 文字列）を全クライアントへ
    func broadcastStatus(_ json: String) {
        queue.async {
            self.lastStatus = json
            for c in self.clients.values { c.sendText(json) }
        }
    }

    /// ディスプレイが作り直されたときなど、古いフレームを捨てる
    func clearLastFrame() {
        queue.async { self.lastFrame = nil }
    }

    // MARK: - HTTP

    private func handleHTTP(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, _, _ in
            guard let self else { conn.cancel(); return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = request.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let rawPath = parts.count > 1 ? String(parts[1]) : "/"
            let path = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"

            let status: String
            let res: Resource
            if let r = self.resources[path] {
                status = "200 OK"; res = r
            } else {
                status = "404 Not Found"
                res = Resource(type: "text/plain; charset=utf-8", body: Data("not found".utf8))
            }
            let header = "HTTP/1.1 \(status)\r\n"
                + "Content-Type: \(res.type)\r\n"
                + "Content-Length: \(res.body.count)\r\n"
                + "Cache-Control: no-cache\r\n"
                + "Connection: close\r\n\r\n"
            var response = Data(header.utf8)
            response.append(res.body)
            conn.send(content: response, completion: .contentProcessed { _ in conn.cancel() })
        }
    }

    // MARK: - WebSocket

    private func handleWebSocket(_ conn: NWConnection) {
        let client = Client(connection: conn)
        let id = ObjectIdentifier(client)
        client.onClose = { [weak self] in
            guard let self else { return }
            if self.clients.removeValue(forKey: id) != nil {
                print("📴 iPhone が切断しました（接続数: \(self.clients.count)）")
                self.notifyCount()
            }
        }
        client.onText = { [weak self] text in
            guard let self, let data = text.data(using: .utf8),
                  let info = try? JSONDecoder().decode(ClientScreenInfo.self, from: data),
                  info.width > 50, info.height > 50, info.ptPerInch > 20, info.scale > 0.2
            else { return }
            DispatchQueue.main.async { self.onScreenInfo?(info) }
        }
        // client はこのハンドラが保持する（close() でハンドラを外して解放）
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { client.close(); return }
            switch state {
            case .ready:
                self.clients[id] = client
                print("📱 iPhone が接続しました: \(Self.describe(conn.endpoint))（接続数: \(self.clients.count)）")
                self.notifyCount()
                client.receiveLoop()
                if let s = self.lastStatus { client.sendText(s) }
                // 画面が静止中でもすぐ表示できるよう、直近のフレームを送る
                if let f = self.lastFrame { client.offer(f) }
            case .failed, .cancelled:
                client.close()
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func notifyCount() {
        let n = clients.count
        DispatchQueue.main.async { self.onClientCountChanged?(n) }
    }

    private static func describe(_ ep: NWEndpoint) -> String {
        if case .hostPort(let host, _) = ep { return "\(host)" }
        return "\(ep)"
    }
}

/// 1 台の iPhone との接続。
/// 「送信済みで ack 未受信のフレーム」を最大 2 枚に制限し、遅延が溜まらないようにする。
private final class Client {
    let connection: NWConnection
    var onClose: (() -> Void)?
    var onText: ((String) -> Void)?

    private var inFlight = 0
    private var pending: Data?
    private var closed = false
    private let maxInFlight = 2

    init(connection: NWConnection) {
        self.connection = connection
    }

    func offer(_ frame: Data) {
        guard !closed else { return }
        if inFlight < maxInFlight {
            send(frame)
        } else {
            pending = frame   // 古い保留フレームは捨てて最新だけ保持
        }
    }

    func sendText(_ text: String) {
        guard !closed else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        connection.send(content: Data(text.utf8), contentContext: ctx, isComplete: true, completion: .idempotent)
    }

    private func ack() {
        inFlight = max(0, inFlight - 1)
        if inFlight < maxInFlight, let p = pending {
            pending = nil
            send(p)
        }
    }

    private func send(_ frame: Data) {
        inFlight += 1
        let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
        let ctx = NWConnection.ContentContext(identifier: "frame", metadata: [meta])
        connection.send(content: frame, contentContext: ctx, isComplete: true, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.close() }
        })
    }

    func receiveLoop() {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, !self.closed else { return }
            if error != nil { self.close(); return }
            if let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata,
               meta.opcode == .close {
                self.close(); return
            }
            if let data, let text = String(data: data, encoding: .utf8) {
                if text == "ack" { self.ack() } else { self.onText?(text) }
            }
            self.receiveLoop()
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        pending = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        onClose?()
        onClose = nil
        onText = nil
    }
}
