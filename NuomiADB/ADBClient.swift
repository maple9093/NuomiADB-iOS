import Foundation
import SwiftUI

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

    private var connection: ADBConnection?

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
