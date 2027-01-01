import Foundation
import SwiftUI
import Network
import Darwin

/// App-facing facade over ADBConnection + ADBSync.
@MainActor
final class ADBClient: ObservableObject {
    @Published var connected = false
    @Published var connecting = false
    @Published var host: String = UserDefaults.standard.string(forKey: "lastHost") ?? ""
    @Published var portText: String = UserDefaults.standard.string(forKey: "lastPort") ?? "5555"
    @Published var recentHosts: [String] = UserDefaults.standard.stringArray(forKey: "recentHosts") ?? []
    @Published var deviceName: String = ""
    @Published var deviceInfo: [(String, String)] = []
    @Published var statusText: String = "未连接"
    @Published var transferProgress: Double = 0
    @Published var transferLabel: String = ""
    @Published var transferring = false
    @Published var scanning = false
    @Published var scanResults: [String] = []
    @Published var scanDone = 0
    @Published var scanTotal = 0
    @Published var scanMessage = ""

    private var connection: ADBConnection?
    private var scanGeneration = 0

    var addressText: String { connected ? "\(host):\(portText)" : "未连接" }

    // MARK: - Connection

    func connect() async {
        let trimmedHost = host.trimmingCharacters(in: .whitespaces)
        guard !trimmedHost.isEmpty, let port = UInt16(portText.trimmingCharacters(in: .whitespaces)) else {
            statusText = "请输入车机 IP 和端口"
            return
        }
        connecting = true
        statusText = "正在连接 \(trimmedHost):\(port)…若车机弹出授权框，请点「允许」"
        let conn = ADBConnection()
        conn.onDisconnect = { [weak self] reason in
            Task { @MainActor in
                self?.connected = false
                self?.statusText = "已断开：\(reason)"
            }
        }
        do {
            try await conn.connect(host: trimmedHost, port: port)
            connection = conn
            connected = true
            host = trimmedHost
            UserDefaults.standard.set(trimmedHost, forKey: "lastHost")
            UserDefaults.standard.set(portText, forKey: "lastPort")
            var recents = recentHosts.filter { $0 != trimmedHost }
            recents.insert(trimmedHost, at: 0)
            recentHosts = Array(recents.prefix(5))
            UserDefaults.standard.set(recentHosts, forKey: "recentHosts")
            statusText = "已连接"
            await refreshDeviceInfo()
        } catch {
            connected = false
            statusText = error.localizedDescription
        }
        connecting = false
    }

    func disconnect() {
        connection?.disconnect()
        connection = nil
        connected = false
        deviceName = ""
        deviceInfo = []
        statusText = "未连接"
    }

    // MARK: - 自动搜索局域网车机（像甲壳虫一样扫 ADB 端口）

    func cancelScan() {
        scanGeneration += 1
        scanning = false
        scanMessage = "已停止搜索"
    }

    func scanLAN() async {
        if scanning { cancelScan(); return }
        guard let port = UInt16(portText.trimmingCharacters(in: .whitespaces)), port > 0 else {
            scanMessage = "端口不对，先填 5555"
            return
        }
        scanGeneration += 1
        let generation = scanGeneration
        let candidates = Self.lanCandidates()
        scanResults = []
        scanDone = 0
        scanTotal = candidates.count
        guard !candidates.isEmpty else {
            scanning = false
            scanMessage = "没找到 Wi-Fi。先让手机和车机连同一个 Wi-Fi，或开手机热点让车机连上，再搜。"
            return
        }
        scanning = true
        scanMessage = "正在搜附近的车机…第一次会弹「本地网络」，点允许。"
        var found: [String] = []
        await withTaskGroup(of: String?.self) { group in
            var index = 0
            let window = 48
            while index < min(window, candidates.count) {
                let ip = candidates[index]
                index += 1
                group.addTask { await Self.probe(host: ip, port: port) ? ip : nil }
            }
            while let result = await group.next() {
                if generation != scanGeneration {
                    group.cancelAll()
                    break
                }
                scanDone += 1
                if let ip = result, !found.contains(ip) {
                    found.append(ip)
                    scanResults = found.sorted { Self.ipSortKey($0) < Self.ipSortKey($1) }
                }
                if index < candidates.count {
                    let ip = candidates[index]
                    index += 1
                    group.addTask { await Self.probe(host: ip, port: port) ? ip : nil }
                }
            }
        }
        guard generation == scanGeneration else { return }
        scanning = false
        if scanResults.isEmpty {
            scanMessage = "没搜到。确认车机开了 ADB 调试、和手机同一个 Wi-Fi / 热点，再搜一次。还不行，去 iPhone 设置里看看这个 App 的「本地网络」有没有打开。"
        } else if scanResults.count == 1 {
            scanMessage = "搜到 1 台，点它就连接。"
        } else {
            scanMessage = "搜到 \(scanResults.count) 台，点车机那个连接。"
        }
    }

    private nonisolated static func ipSortKey(_ ip: String) -> UInt32 {
        ipToUInt32(ip) ?? 0
    }

    private nonisolated static func ipToUInt32(_ ip: String) -> UInt32? {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard let n = UInt32(part), n <= 255 else { return nil }
            value = (value << 8) | n
        }
        return value
    }

    private nonisolated static func uint32ToIP(_ value: UInt32) -> String {
        "\((value >> 24) & 255).\((value >> 16) & 255).\((value >> 8) & 255).\(value & 255)"
    }

    /// 本机 Wi-Fi / 热点网段里的所有地址（不含自己），网关排最前。
    private nonisolated static func lanCandidates() -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for (ip, mask) in localIPv4Addresses() {
            guard let ipValue = ipToUInt32(ip) else { continue }
            var maskValue = ipToUInt32(mask) ?? 0xFFFF_FF00
            // 网段太大就只搜自己所在的 /24，免得搜太久
            if ~maskValue > 1022 { maskValue = 0xFFFF_FF00 }
            let network = ipValue & maskValue
            let broadcast = network | ~maskValue
            guard broadcast > network + 1 else { continue }
            var hosts: [UInt32] = []
            var current = network + 1
            while current < broadcast {
                if current != ipValue { hosts.append(current) }
                current += 1
            }
            // 网关（通常是 .1）最可能是车机热点，先搜它
            if let gateway = hosts.first, gateway == network + 1 {
                hosts.removeFirst()
                hosts.insert(gateway, at: 0)
            }
            for host in hosts {
                let text = uint32ToIP(host)
                if seen.insert(text).inserted { ordered.append(text) }
            }
        }
        return ordered
    }

    /// (IP, 子网掩码)，只看 Wi-Fi 和手机热点接口，不看蜂窝。
    private nonisolated static func localIPv4Addresses() -> [(String, String)] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var results: [(String, String)] = []
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let entry = current.pointee
            pointer = entry.ifa_next
            let name = String(cString: entry.ifa_name)
            let flags = Int32(entry.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard name.hasPrefix("en") || name.hasPrefix("bridge") || name.hasPrefix("ap") else { continue }
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            guard let ip = numericHost(addr) else { continue }
            let mask = entry.ifa_netmask.flatMap { numericHost($0) } ?? "255.255.255.0"
            if !results.contains(where: { $0.0 == ip }) {
                results.append((ip, mask))
            }
        }
        return results
    }

    private nonisolated static func numericHost(_ addr: UnsafeMutablePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                 &host, socklen_t(host.count),
                                 nil, 0, NI_NUMERICHOST)
        guard result == 0 else { return nil }
        return String(cString: host)
    }

    /// 只试 TCP 能不能连上 ADB 端口，不发 ADB 握手，免得车机弹授权框。
    private nonisolated static func probe(host: String, port: UInt16) async -> Bool {
        await withCheckedContinuation { continuation in
            let box = ProbeBox(continuation: continuation)
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                box.finish(false)
                return
            }
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            box.connection = conn
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.finish(true)
                case .failed, .cancelled:
                    box.finish(false)
                default:
                    break
                }
            }
            conn.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.75) {
                box.finish(false)
            }
        }
    }

    func refreshDeviceInfo() async {
        guard let connection else { return }
        let script = "echo MODEL=$(getprop ro.product.model); echo BRAND=$(getprop ro.product.brand); echo ANDROID=$(getprop ro.build.version.release); echo SDK=$(getprop ro.build.version.sdk); echo SERIAL=$(getprop ro.serialno)"
        guard let out = try? await connection.shell(script) else { return }
        var info: [(String, String)] = []
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            switch key {
            case "MODEL": deviceName = value; info.append(("型号", value))
            case "BRAND": info.append(("品牌", value))
            case "ANDROID": info.append(("安卓版本", value))
            case "SDK": info.append(("SDK", value))
            case "SERIAL": if !value.isEmpty { info.append(("序列号", value)) }
            default: break
            }
        }
        deviceInfo = info
    }

    private func requireConnection() throws -> ADBConnection {
        guard connected, let connection else { throw ADBError.notConnected }
        return connection
    }

    // MARK: - Shell / device

    func shell(_ command: String) async throws -> String {
        try await requireConnection().shell(command)
    }

    func reboot() async throws {
        _ = try await shell("reboot")
    }

    func installedApps() async throws -> [String] {
        let out = try await shell("pm list packages -3")
        return out.split(separator: "\n")
            .map { $0.replacingOccurrences(of: "package:", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted()
    }

    func logcatTail(lines: Int = 200) async throws -> String {
        try await shell("logcat -d -t \(lines)")
    }

    func screenshot() async throws -> Data {
        let conn = try requireConnection()
        let remote = "/sdcard/nuomi_screenshot.png"
        _ = try await conn.shell("screencap -p \(remote)")
        let sync = try await ADBSync.open(conn)
        let data = try await sync.pullData(path: remote)
        sync.close()
        _ = try? await conn.shell("rm \(remote)")
        guard data.count > 100 else { throw ADBError.syncFailed("截图失败，车机未生成图片") }
        return data
    }

    // MARK: - Install APK

    /// Push APK to /data/local/tmp then `pm install -r`. Returns pm output.
    func installAPK(fileURL: URL) async throws -> String {
        let conn = try requireConnection()
        let safeName = Self.sanitizedFileName(fileURL.lastPathComponent)
        let remote = "/data/local/tmp/\(safeName)"
        transferring = true
        transferLabel = "正在上传 \(safeName)…"
        transferProgress = 0
        defer { transferring = false }
        let sync = try await ADBSync.open(conn)
        do {
            try await sync.push(fileURL: fileURL, to: remote) { [weak self] p in
                Task { @MainActor in self?.transferProgress = p * 0.85 }
            }
        } catch {
            sync.close()
            throw error
        }
        sync.close()
        transferLabel = "正在安装…"
        transferProgress = 0.9
        let out = try await conn.shell("pm install -r \(remote)")
        _ = try? await conn.shell("rm \(remote)")
        transferProgress = 1
        transferLabel = out.contains("Success") ? "安装成功" : "安装结果见下方"
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Upload images to /sdcard/Pictures + media scan

    /// Batch-upload images; triggers media scanner per file so the head unit
    /// gallery can see them. Returns per-file result lines.
    func uploadImages(items: [(data: Data, fileName: String)]) async throws -> [String] {
        let conn = try requireConnection()
        _ = try await conn.shell("mkdir -p /sdcard/Pictures")
        transferring = true
        defer { transferring = false }
        var results: [String] = []
        for (index, item) in items.enumerated() {
            let name = Self.sanitizedFileName(item.fileName)
            let remote = "/sdcard/Pictures/\(name)"
            transferLabel = "正在传图片 \(index + 1)/\(items.count)：\(name)"
            transferProgress = Double(index) / Double(max(items.count, 1))
            do {
                let sync = try await ADBSync.open(conn)
                do {
                    try await sync.push(data: item.data, to: remote) { [weak self] p in
                        Task { @MainActor in
                            self?.transferProgress = (Double(index) + p) / Double(max(items.count, 1))
                        }
                    }
                } catch {
                    sync.close()
                    throw error
                }
                sync.close()
                // Let the gallery see it (works on Android 4.2; harmless later).
                _ = try? await conn.shell(
                    "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file://\(remote)")
                results.append("✓ \(name)")
            } catch {
                results.append("✗ \(name)：\(error.localizedDescription)")
            }
        }
        transferProgress = 1
        transferLabel = "图片传输完成"
        return results
    }

    // MARK: - File transfer

    func listDirectory(_ path: String) async throws -> [RemoteFile] {
        let conn = try requireConnection()
        let sync = try await ADBSync.open(conn)
        defer { sync.close() }
        return try await sync.list(path: path)
    }

    func uploadFile(fileURL: URL, toDirectory dir: String) async throws {
        let conn = try requireConnection()
        let name = Self.sanitizedFileName(fileURL.lastPathComponent)
        let remote = (dir.hasSuffix("/") ? dir : dir + "/") + name
        transferring = true
        transferLabel = "正在上传 \(name)…"
        transferProgress = 0
        defer { transferring = false }
        let sync = try await ADBSync.open(conn)
        do {
            try await sync.push(fileURL: fileURL, to: remote) { [weak self] p in
                Task { @MainActor in self?.transferProgress = p }
            }
        } catch {
            sync.close()
            throw error
        }
        sync.close()
        transferLabel = "上传完成：\(remote)"
    }

    /// Download to app Documents/Downloads, returns local URL for sharing.
    func downloadFile(remotePath: String, expectedSize: UInt32) async throws -> URL {
        let conn = try requireConnection()
        let name = Self.sanitizedFileName((remotePath as NSString).lastPathComponent)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let local = dir.appendingPathComponent(name)
        transferring = true
        transferLabel = "正在下载 \(name)…"
        transferProgress = 0
        defer { transferring = false }
        let sync = try await ADBSync.open(conn)
        do {
            try await sync.pull(path: remotePath, to: local) { [weak self] received in
                Task { @MainActor in
                    if expectedSize > 0 {
                        self?.transferProgress = min(Double(received) / Double(expectedSize), 1)
                    }
                }
            }
        } catch {
            sync.close()
            throw error
        }
        sync.close()
        transferProgress = 1
        transferLabel = "下载完成：\(name)"
        return local
    }

    func deleteRemote(path: String, isDirectory: Bool) async throws {
        let cmd = isDirectory ? "rm -rf \"\(path)\"" : "rm \"\(path)\""
        _ = try await shell(cmd)
    }

    func makeDirectory(path: String) async throws {
        _ = try await shell("mkdir -p \"\(path)\"")
    }

    static func sanitizedFileName(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>| \t\n")
        let cleaned = name.components(separatedBy: bad).filter { !$0.isEmpty }.joined(separator: "_")
        return cleaned.isEmpty ? "file_\(Int(Date().timeIntervalSince1970))" : cleaned
    }
}

/// 保证扫描探测只回调一次（连上 / 失败 / 超时谁先到算谁）。
private final class ProbeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let continuation: CheckedContinuation<Bool, Never>
    var connection: NWConnection?

    init(continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func finish(_ value: Bool) {
        lock.lock()
        if done {
            lock.unlock()
            return
        }
        done = true
        let conn = connection
        connection = nil
        lock.unlock()
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        continuation.resume(returning: value)
    }
}
