import Foundation

struct RemoteFile: Identifiable, Hashable {
    var name: String
    var mode: UInt32
    var size: UInt32
    var mtime: UInt32
    var id: String { name }
    var isDirectory: Bool { (mode & 0o170000) == 0o040000 }
    var sizeText: String {
        if isDirectory { return "文件夹" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
}

/// ADB sync: service (AOSP SYNC.TXT): LIST / STAT / RECV / SEND.
/// One sync request per stream; open a fresh stream per operation.
final class ADBSync {
    private let stream: ADBStream
    private init(stream: ADBStream) { self.stream = stream }

    static func open(_ connection: ADBConnection) async throws -> ADBSync {
        ADBSync(stream: try await connection.openStream(service: "sync:"))
    }

    func close() { stream.close() }

    // MARK: - Framing helpers

    private func sendRequest(_ id: String, path: String) async throws {
        var data = Data(id.utf8)
        let pathData = Data(path.utf8)
        data.appendLE(UInt32(pathData.count))
        data.append(pathData)
        try await stream.write(data)
    }

    private func readHeader() async throws -> (id: String, value: UInt32) {
        let h = try await stream.readExact(8)
        let id = String(decoding: h[h.startIndex..<(h.startIndex + 4)], as: UTF8.self)
        return (id, h.leUInt32(at: 4))
    }

    private func readFailMessage(length: UInt32) async throws -> String {
        guard length > 0, length < 65536 else { return "未知错误" }
        let data = try await stream.readExact(Int(length))
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - LIST / STAT

    func list(path: String) async throws -> [RemoteFile] {
        try await sendRequest("LIST", path: path)
        var files: [RemoteFile] = []
        while true {
            let (id, mode) = try await readHeader()
            switch id {
            case "DENT":
                let rest = try await stream.readExact(12)
                let size = rest.leUInt32(at: 0)
                let mtime = rest.leUInt32(at: 4)
                let nameLen = Int(rest.leUInt32(at: 8))
                let nameData = try await stream.readExact(nameLen)
                let name = String(decoding: nameData, as: UTF8.self)
                if name != "." && name != ".." {
                    files.append(RemoteFile(name: name, mode: mode, size: size, mtime: mtime))
                }
            case "DONE":
                _ = try await stream.readExact(12) // trailing zero fields of SyncDent
                return files.sorted {
                    if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            case "FAIL":
                throw ADBError.syncFailed(try await readFailMessage(length: mode))
            default:
                throw ADBError.syncFailed("意外的同步响应：\(id)")
            }
        }
    }

    func stat(path: String) async throws -> RemoteFile? {
        try await sendRequest("STAT", path: path)
        let (id, mode) = try await readHeader()
        switch id {
        case "STAT":
            let rest = try await stream.readExact(8)
            if mode == 0 { return nil }
            return RemoteFile(name: (path as NSString).lastPathComponent,
                              mode: mode,
                              size: rest.leUInt32(at: 0),
                              mtime: rest.leUInt32(at: 4))
        case "FAIL":
            throw ADBError.syncFailed(try await readFailMessage(length: mode))
        default:
            throw ADBError.syncFailed("意外的同步响应：\(id)")
        }
    }

    // MARK: - RECV (pull)

    func pullData(path: String, progress: ((Int64) -> Void)? = nil) async throws -> Data {
        try await sendRequest("RECV", path: path)
        var out = Data()
        while true {
            let (id, length) = try await readHeader()
            switch id {
            case "DATA":
                let chunk = try await stream.readExact(Int(length))
                out.append(chunk)
                progress?(Int64(out.count))
            case "DONE":
                return out
            case "FAIL":
                throw ADBError.syncFailed(try await readFailMessage(length: length))
            default:
                throw ADBError.syncFailed("意外的同步响应：\(id)")
            }
        }
    }

    func pull(path: String, to localURL: URL, progress: ((Int64) -> Void)? = nil) async throws {
        FileManager.default.createFile(atPath: localURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: localURL)
        defer { try? handle.close() }
        try await sendRequest("RECV", path: path)
        var total: Int64 = 0
        while true {
            let (id, length) = try await readHeader()
            switch id {
            case "DATA":
                let chunk = try await stream.readExact(Int(length))
                try handle.write(contentsOf: chunk)
                total += Int64(chunk.count)
                progress?(total)
            case "DONE":
                return
            case "FAIL":
                throw ADBError.syncFailed(try await readFailMessage(length: length))
            default:
                throw ADBError.syncFailed("意外的同步响应：\(id)")
            }
        }
    }

    // MARK: - SEND (push)

    func push(data: Data, to remotePath: String, mode: UInt32 = 0o644,
              progress: ((Double) -> Void)? = nil) async throws {
        try await sendRequest("SEND", path: "\(remotePath),\(mode)")
        var offset = 0
        let total = max(data.count, 1)
        while offset < data.count {
            let end = min(offset + 64 * 1024, data.count)
            var frame = Data("DATA".utf8)
            frame.appendLE(UInt32(end - offset))
            frame.append(data[(data.startIndex + offset)..<(data.startIndex + end)])
            try await stream.write(frame)
            offset = end
            progress?(Double(offset) / Double(total))
        }
        try await finishSend()
        progress?(1)
    }

    func push(fileURL: URL, to remotePath: String, mode: UInt32 = 0o644,
              progress: ((Double) -> Void)? = nil) async throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let total = max((attrs[.size] as? NSNumber)?.int64Value ?? 1, 1)
        try await sendRequest("SEND", path: "\(remotePath),\(mode)")
        var sent: Int64 = 0
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            var frame = Data("DATA".utf8)
            frame.appendLE(UInt32(chunk.count))
            frame.append(chunk)
            try await stream.write(frame)
            sent += Int64(chunk.count)
            progress?(Double(sent) / Double(total))
        }
        try await finishSend()
        progress?(1)
    }

    private func finishSend() async throws {
        var done = Data("DONE".utf8)
        done.appendLE(UInt32(Date().timeIntervalSince1970))
        try await stream.write(done)
        let (id, length) = try await readHeader()
        switch id {
        case "OKAY":
            return
        case "FAIL":
            throw ADBError.syncFailed(try await readFailMessage(length: length))
        default:
            throw ADBError.syncFailed("意外的同步响应：\(id)")
        }
    }
}
