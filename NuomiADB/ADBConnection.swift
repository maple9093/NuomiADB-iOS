import Foundation
import Network

/// One ADB stream (shell:, sync:, ...). All mutable state is touched only on
/// the connection queue.
final class ADBStream {
    let localID: UInt32
    var remoteID: UInt32?
    var buffer = Data()
    var closed = false
    var closeError: Error?
    var openContinuation: CheckedContinuation<Void, Error>?
    var writeContinuation: CheckedContinuation<Void, Error>?
    var readWaiters: [(count: Int, cont: CheckedContinuation<Data, Error>)] = []
    var endWaiters: [CheckedContinuation<Data, Error>] = []
    var collected = Data()
    weak var connection: ADBConnection?

    init(localID: UInt32) { self.localID = localID }

    func write(_ data: Data) async throws {
        guard let connection else { throw ADBError.disconnected }
        try await connection.writeToStream(self, data: data)
    }

    func readExact(_ count: Int) async throws -> Data {
        guard let connection else { throw ADBError.disconnected }
        return try await connection.readFromStream(self, count: count)
    }

    func readToEnd() async throws -> Data {
        guard let connection else { throw ADBError.disconnected }
        return try await connection.readStreamToEnd(self)
    }

    func close() {
        connection?.closeStream(self)
    }
}

/// ADB transport over TCP (classic ADB, e.g. head unit port 5555).
/// Handles CNXN/AUTH handshake with RSA identity and stream multiplexing.
final class ADBConnection {
    private let queue = DispatchQueue(label: "com.aple.nuomiadb.connection")
    private var nw: NWConnection?
    private var recvBuffer = Data()
    private var streams: [UInt32: ADBStream] = [:]
    private var nextLocalID: UInt32 = 1
    private var key: ADBKey?
    private var authStage = 0
    private var handshakeContinuation: CheckedContinuation<Void, Error>?
    private var handshakeTimeout: DispatchWorkItem?

    private(set) var banner: String = ""
    private(set) var deviceMaxPayload: Int = 4096
    private(set) var isConnected = false
    var onDisconnect: ((String) -> Void)?

    // MARK: - Connect / disconnect

    func connect(host: String, port: UInt16) async throws {
        disconnectInternal(notify: false)
        key = try ADBKey()
        authStage = 0
        banner = ""
        isConnected = false
        recvBuffer = Data()

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw ADBError.invalidInput("端口不合法")
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        nw = conn

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                self.handshakeContinuation = cont
                let timeout = DispatchWorkItem { [weak self] in
                    guard let self, !self.isConnected else { return }
                    self.failHandshake(ADBError.timeout("连接/授权等待超时。若车机弹出了授权框，请点「允许」后重试"))
                    self.disconnectInternal(notify: false)
                }
                self.handshakeTimeout = timeout
                self.queue.asyncAfter(deadline: .now() + 75, execute: timeout)
            }
            conn.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                self.queue.async {
                    switch state {
                    case .ready:
                        var bannerData = Data("host::".utf8)
                        bannerData.append(0)
                        self.send(ADBMessage(command: .cnxn,
                                             arg0: ADBMessage.protocolVersion,
                                             arg1: ADBMessage.maxPayload,
                                             payload: bannerData))
                        self.receiveLoop()
                    case .failed(let err):
                        if self.isConnected {
                            self.handleDisconnect(reason: err.localizedDescription)
                        } else {
                            self.failHandshake(ADBError.connectionFailed(err.localizedDescription))
                        }
                    case .cancelled:
                        break
                    default:
                        break
                    }
                }
            }
            conn.start(queue: queue)
        }
    }

    func disconnect() {
        queue.async { self.disconnectInternal(notify: true) }
    }

    private func disconnectInternal(notify: Bool) {
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        let wasConnected = isConnected
        isConnected = false
        nw?.cancel()
        nw = nil
        for stream in streams.values {
            stream.closed = true
            stream.openContinuation?.resume(throwing: ADBError.disconnected)
            stream.openContinuation = nil
            stream.writeContinuation?.resume(throwing: ADBError.disconnected)
            stream.writeContinuation = nil
            for w in stream.readWaiters { w.cont.resume(throwing: ADBError.disconnected) }
            stream.readWaiters.removeAll()
            for w in stream.endWaiters { w.resume(returning: stream.collected) }
            stream.endWaiters.removeAll()
        }
        streams.removeAll()
        if notify && wasConnected {
            let cb = onDisconnect
            DispatchQueue.main.async { cb?("连接已断开") }
        }
    }

    private func handleDisconnect(reason: String) {
        let wasConnected = isConnected
        disconnectInternal(notify: false)
        if wasConnected {
            let cb = onDisconnect
            DispatchQueue.main.async { cb?(reason) }
        }
    }

    private func failHandshake(_ error: Error) {
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        handshakeContinuation?.resume(throwing: error)
        handshakeContinuation = nil
    }

    // MARK: - Sending / receiving

    private func send(_ message: ADBMessage) {
        nw?.send(content: message.encoded(), completion: .contentProcessed { _ in })
    }

    private func receiveLoop() {
        nw?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            self.queue.async {
                if let data, !data.isEmpty {
                    self.recvBuffer.append(data)
                    self.parseBuffer()
                }
                if let error {
                    if self.isConnected {
                        self.handleDisconnect(reason: error.localizedDescription)
                    } else {
                        self.failHandshake(ADBError.connectionFailed(error.localizedDescription))
                    }
                    return
                }
                if isComplete {
                    if self.isConnected {
                        self.handleDisconnect(reason: "车机关闭了连接")
                    } else {
                        self.failHandshake(ADBError.connectionFailed("车机关闭了连接（端口可能未开 ADB）"))
                    }
                    return
                }
                self.receiveLoop()
            }
        }
    }

    private func parseBuffer() {
        while true {
            let header: (command: ADBMessage.Command, arg0: UInt32, arg1: UInt32, length: Int)?
            do {
                header = try ADBMessage.decodeHeader(recvBuffer)
            } catch {
                if isConnected { handleDisconnect(reason: error.localizedDescription) }
                else { failHandshake(error) }
                return
            }
            guard let header else { return }
            let total = ADBMessage.headerSize + header.length
            guard recvBuffer.count >= total else { return }
            let payloadStart = recvBuffer.startIndex + ADBMessage.headerSize
            let payload = Data(recvBuffer[payloadStart..<(payloadStart + header.length)])
            recvBuffer.removeSubrange(recvBuffer.startIndex..<(recvBuffer.startIndex + total))
            handle(ADBMessage(command: header.command, arg0: header.arg0, arg1: header.arg1, payload: payload))
        }
    }

    private func handle(_ msg: ADBMessage) {
        switch msg.command {
        case .cnxn:
            banner = String(data: msg.payload, encoding: .utf8)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? ""
            if msg.arg1 > 0 { deviceMaxPayload = Int(msg.arg1) }
            isConnected = true
            handshakeTimeout?.cancel()
            handshakeTimeout = nil
            handshakeContinuation?.resume()
            handshakeContinuation = nil

        case .auth:
            guard msg.arg0 == 1, let key else { return } // TOKEN
            do {
                if authStage == 0 {
                    authStage = 1
                    let sig = try key.sign(token: msg.payload)
                    send(ADBMessage(command: .auth, arg0: 2, arg1: 0, payload: sig))
                } else if authStage == 1 {
                    authStage = 2
                    // Unknown key: send public key, head unit shows allow prompt.
                    let pub = try key.androidPublicKeyPayload()
                    send(ADBMessage(command: .auth, arg0: 3, arg1: 0, payload: pub))
                } else {
                    failHandshake(ADBError.authFailed("车机拒绝了授权，请在车机上点「允许」后重试"))
                    disconnectInternal(notify: false)
                }
            } catch {
                failHandshake(error)
                disconnectInternal(notify: false)
            }

        case .stls:
            failHandshake(ADBError.authFailed("该设备要求无线调试 TLS 配对（安卓11+），本应用支持经典 ADB 端口（如 5555）"))
            disconnectInternal(notify: false)

        case .okay:
            guard let stream = streams[msg.arg1] else { return }
            if stream.remoteID == nil {
                stream.remoteID = msg.arg0
                stream.openContinuation?.resume()
                stream.openContinuation = nil
            } else {
                stream.writeContinuation?.resume()
                stream.writeContinuation = nil
            }

        case .wrte:
            guard let stream = streams[msg.arg1] else {
                send(ADBMessage(command: .clse, arg0: 0, arg1: msg.arg0, payload: Data()))
                return
            }
            stream.buffer.append(msg.payload)
            stream.collected.append(msg.payload)
            if let remote = stream.remoteID {
                send(ADBMessage(command: .okay, arg0: stream.localID, arg1: remote, payload: Data()))
            }
            satisfyReaders(stream)

        case .clse:
            guard let stream = streams[msg.arg1] else { return }
            if stream.remoteID == nil {
                stream.openContinuation?.resume(throwing: ADBError.streamRefused("服务被拒绝"))
                stream.openContinuation = nil
            }
            stream.closed = true
            streams.removeValue(forKey: stream.localID)
            stream.writeContinuation?.resume(throwing: ADBError.disconnected)
            stream.writeContinuation = nil
            satisfyReaders(stream)
            for w in stream.endWaiters { w.resume(returning: stream.collected) }
            stream.endWaiters.removeAll()

        case .open, .sync:
            break
        }
    }

    private func satisfyReaders(_ stream: ADBStream) {
        var remaining: [(count: Int, cont: CheckedContinuation<Data, Error>)] = []
        for waiter in stream.readWaiters {
            if stream.buffer.count >= waiter.count {
                let start = stream.buffer.startIndex
                let chunk = Data(stream.buffer[start..<(start + waiter.count)])
                stream.buffer.removeSubrange(start..<(start + waiter.count))
                waiter.cont.resume(returning: chunk)
            } else if stream.closed {
                waiter.cont.resume(throwing: ADBError.disconnected)
            } else {
                remaining.append(waiter)
            }
        }
        stream.readWaiters = remaining
    }

    // MARK: - Streams

    func openStream(service: String) async throws -> ADBStream {
        guard isConnected else { throw ADBError.notConnected }
        let stream: ADBStream = await withCheckedContinuation { cont in
            queue.async {
                let s = ADBStream(localID: self.nextLocalID)
                self.nextLocalID += 1
                s.connection = self
                self.streams[s.localID] = s
                cont.resume(returning: s)
            }
        }
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                queue.async {
                    stream.openContinuation = cont
                    var payload = Data(service.utf8)
                    payload.append(0)
                    self.send(ADBMessage(command: .open, arg0: stream.localID, arg1: 0, payload: payload))
                    self.queue.asyncAfter(deadline: .now() + 20) { [weak self] in
                        guard let self, stream.remoteID == nil, stream.openContinuation != nil else { return }
                        stream.openContinuation?.resume(throwing: ADBError.timeout("打开服务超时：\(service)"))
                        stream.openContinuation = nil
                        self.streams.removeValue(forKey: stream.localID)
                    }
                }
            }
        } catch {
            queue.async { self.streams.removeValue(forKey: stream.localID) }
            throw error
        }
        return stream
    }

    func writeToStream(_ stream: ADBStream, data: Data) async throws {
        guard let remote = stream.remoteID else { throw ADBError.disconnected }
        let chunkSize = max(1024, min(deviceMaxPayload, 64 * 1024))
        var offset = 0
        while offset < data.count {
            let end = min(offset + chunkSize, data.count)
            let chunk = Data(data[(data.startIndex + offset)..<(data.startIndex + end)])
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                queue.async {
                    if stream.closed {
                        cont.resume(throwing: ADBError.disconnected)
                        return
                    }
                    stream.writeContinuation = cont
                    self.send(ADBMessage(command: .wrte, arg0: stream.localID, arg1: remote, payload: chunk))
                }
            }
            offset = end
        }
    }

    func readFromStream(_ stream: ADBStream, count: Int) async throws -> Data {
        if count == 0 { return Data() }
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                stream.readWaiters.append((count: count, cont: cont))
                self.satisfyReaders(stream)
            }
        }
    }

    func readStreamToEnd(_ stream: ADBStream) async throws -> Data {
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                if stream.closed {
                    cont.resume(returning: stream.collected)
                } else {
                    stream.endWaiters.append(cont)
                }
            }
        }
    }

    func closeStream(_ stream: ADBStream) {
        queue.async {
            guard let remote = stream.remoteID else {
                self.streams.removeValue(forKey: stream.localID)
                return
            }
            self.send(ADBMessage(command: .clse, arg0: stream.localID, arg1: remote, payload: Data()))
            stream.closed = true
            self.streams.removeValue(forKey: stream.localID)
            for w in stream.endWaiters { w.resume(returning: stream.collected) }
            stream.endWaiters.removeAll()
        }
    }

    // MARK: - Convenience: shell

    /// Run a shell command (classic shell: service, compatible with Android 4.2)
    /// and return combined stdout+stderr as text.
    func shell(_ command: String) async throws -> String {
        let stream = try await openStream(service: "shell:\(command)")
        let data = try await stream.readToEnd()
        return String(decoding: data, as: UTF8.self)
    }

    func shellData(_ command: String) async throws -> Data {
        let stream = try await openStream(service: "shell:\(command)")
        return try await stream.readToEnd()
    }
}
