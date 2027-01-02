import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

// MARK: - 装 App

struct InstallView: View {
    @EnvironmentObject var client: ADBClient
    @State private var showImporter = false
    @State private var pickedURL: URL?
    @State private var pickedName = ""
    @State private var pickedSize = ""
    @State private var result = ""
    @State private var busy = false

    var body: some View {
        ZStack {
            GlassBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 14) {
                            Label("从「文件」选择 APK", systemImage: "doc.badge.plus")
                                .font(.headline)
                            if !pickedName.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(pickedName).fontWeight(.medium)
                                    Text(pickedSize).font(.subheadline).foregroundStyle(.secondary)
                                }
                            } else {
                                Text("支持车机桌面等任意 APK，覆盖安装保留数据。")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Button(pickedName.isEmpty ? "选择 APK 文件" : "重新选择") {
                                showImporter = true
                            }
                            .buttonStyle(PrimaryButtonStyle(colors: [.blue, .cyan]))
                        }
                        .padding(18)
                    }

                    if !client.connected {
                        GlassCard(cornerRadius: 18) {
                            Label("还没连车机：先回首页连接，再回来安装。文件可以先选好。", systemImage: "wifi.exclamationmark")
                                .font(.subheadline).foregroundStyle(.orange)
                                .padding(14)
                        }
                    }

                    if pickedURL != nil {
                        Button {
                            install()
                        } label: {
                            Text(busy ? "安装中…" : "一键安装到车机")
                        }
                        .buttonStyle(PrimaryButtonStyle(colors: [.green, .teal]))
                        .disabled(busy)
                    }

                    TransferProgressView(client: client)

                    if !result.isEmpty {
                        GlassCard(cornerRadius: 18) {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(result.contains("Success") ? "安装成功" : "安装结果",
                                      systemImage: result.contains("Success") ? "checkmark.circle.fill" : "info.circle.fill")
                                    .font(.headline)
                                    .foregroundStyle(result.contains("Success") ? .green : .primary)
                                Text(result)
                                    .font(.system(.footnote, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                        }
                    }
                }
                .padding(20)
            }
        }
        .navigationTitle("装 App")
        .navigationBarTitleDisplayMode(.large)
        .sheet(isPresented: $showImporter) {
            DocumentPicker(contentTypes: [.item], allowsMultipleSelection: false) { urls in
                if let url = urls.first { copyPicked(url) }
                else { result = "没有选文件，点「选择 APK 文件」再选一次。" }
            }
        }
    }

    private func copyPicked(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: tmp)
        do {
            try FileManager.default.copyItem(at: url, to: tmp)
            pickedURL = tmp
            pickedName = url.lastPathComponent
            let attrs = try? FileManager.default.attributesOfItem(atPath: tmp.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            pickedSize = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            result = "已选好：\(url.lastPathComponent)，点下面「一键安装到车机」。"
        } catch {
            result = "读取文件失败：\(error.localizedDescription)"
        }
    }

    private func install() {
        guard let pickedURL else { return }
        guard client.connected else {
            result = "还没连车机。先回首页连接车机，再点安装。"
            return
        }
        busy = true
        result = ""
        Task {
            do {
                result = try await client.installAPK(fileURL: pickedURL)
            } catch {
                result = error.localizedDescription
            }
            busy = false
        }
    }
}

// MARK: - 传图片

struct PhotosUploadView: View {
    @EnvironmentObject var client: ADBClient
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var images: [(data: Data, fileName: String)] = []
    @State private var showFileImporter = false
    @State private var results: [String] = []
    @State private var busy = false
    @State private var loading = false

    var body: some View {
        ZStack {
            GlassBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 14) {
                            Label("传到车机 /sdcard/Pictures/", systemImage: "photo.on.rectangle.angled")
                                .font(.headline)
                            Text("传完自动刷新车机相册。支持多选批量上传。")
                                .font(.subheadline).foregroundStyle(.secondary)
                            PhotosPicker(selection: $pickerItems, matching: .images) {
                                Text("从相册选图片")
                                    .font(.headline).foregroundStyle(.white)
                                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                                    .background(LinearGradient(colors: [.purple, .pink],
                                                               startPoint: .leading, endPoint: .trailing),
                                                in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                            Button("从「文件」选图片") { showFileImporter = true }
                                .font(.headline)
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(.white.opacity(0.55),
                                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            if loading { ProgressView("正在读取图片…") }
                        }
                        .padding(18)
                    }

                    if !images.isEmpty {
                        Text("已选 \(images.count) 张")
                            .font(.headline).padding(.horizontal, 4)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 10)], spacing: 10) {
                            ForEach(Array(images.enumerated()), id: \.offset) { _, item in
                                if let ui = UIImage(data: item.data) {
                                    Image(uiImage: ui)
                                        .resizable().scaledToFill()
                                        .frame(width: 84, height: 84)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                            }
                        }
                        Button {
                            upload()
                        } label: {
                            Text(busy ? "上传中…" : "上传 \(images.count) 张到车机")
                        }
                        .buttonStyle(PrimaryButtonStyle(colors: [.purple, .pink]))
                        .disabled(busy)
                    }

                    TransferProgressView(client: client)

                    if !results.isEmpty {
                        GlassCard(cornerRadius: 18) {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(results, id: \.self) { line in
                                    Text(line).font(.subheadline)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                        }
                    }
                }
                .padding(20)
            }
        }
        .navigationTitle("传图片")
        .navigationBarTitleDisplayMode(.large)
        .onChange(of: pickerItems) { items in
            Task { await loadPicked(items) }
        }
        .sheet(isPresented: $showFileImporter) {
            DocumentPicker(contentTypes: [.image], allowsMultipleSelection: true) { urls in
                for url in urls {
                    if let data = try? Data(contentsOf: url) {
                        images.append((data: data, fileName: url.lastPathComponent))
                    }
                }
                if urls.isEmpty { results = ["没有选图片，点按钮再选一次。"] }
            }
        }
    }

    private func loadPicked(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        loading = true
        let stamp = Self.timestamp()
        for (i, item) in items.enumerated() {
            guard let raw = try? await item.loadTransferable(type: Data.self) else { continue }
            // Normalize HEIC etc. to JPEG so the old head unit can display it.
            if let ui = UIImage(data: raw), let jpeg = ui.jpegData(compressionQuality: 0.92) {
                images.append((data: jpeg, fileName: "IMG_\(stamp)_\(i + 1).jpg"))
            } else {
                images.append((data: raw, fileName: "IMG_\(stamp)_\(i + 1).jpg"))
            }
        }
        loading = false
    }

    private func upload() {
        busy = true
        results = []
        Task {
            do {
                results = try await client.uploadImages(items: images)
                if results.allSatisfy({ $0.hasPrefix("✓") }) {
                    images = []
                    pickerItems = []
                }
            } catch {
                results = [error.localizedDescription]
            }
            busy = false
        }
    }

    private static func timestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: Date())
    }
}

// MARK: - 文件传输

struct FilesView: View {
    @EnvironmentObject var client: ADBClient
    @State private var path = "/sdcard"
    @State private var files: [RemoteFile] = []
    @State private var loading = false
    @State private var errorText = ""
    @State private var showImporter = false
    @State private var shareItem: ShareItem?
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var deleteTarget: RemoteFile?

    var body: some View {
        ZStack {
            GlassBackground()
            VStack(spacing: 14) {
                pathBar
                Button {
                    if client.connected { showImporter = true }
                    else { errorText = "还没连车机。先回首页连接车机，再上传文件。" }
                } label: {
                    Label("上传文件到车机", systemImage: "arrow.up.circle.fill")
                }
                .buttonStyle(PrimaryButtonStyle(colors: [.blue, .cyan]))
                .padding(.horizontal, 20)
                TransferProgressView(client: client)
                    .padding(.horizontal, 20)
                if loading {
                    Spacer(); ProgressView("正在读取目录…"); Spacer()
                } else if !errorText.isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle).foregroundStyle(.orange)
                        Text(errorText).multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                        Button("重试") { Task { await reload() } }
                    }
                    .padding(24)
                    Spacer()
                } else {
                    List {
                        ForEach(files) { file in
                            Button {
                                tap(file)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: file.isDirectory ? "folder.fill" : "doc.fill")
                                        .foregroundStyle(file.isDirectory ? .orange : .blue)
                                        .frame(width: 26)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(file.name).foregroundStyle(.primary).lineLimit(1)
                                        Text(file.sizeText).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if file.isDirectory {
                                        Image(systemName: "chevron.right")
                                            .font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        Image(systemName: "arrow.down.circle")
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                            .listRowBackground(Color.white.opacity(0.45))
                            .contextMenu {
                                if !file.isDirectory {
                                    Button { download(file) } label: {
                                        Label("下载到 iPhone", systemImage: "arrow.down.circle")
                                    }
                                }
                                Button(role: .destructive) { deleteTarget = file } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .navigationTitle("文件传输")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showNewFolder = true } label: { Image(systemName: "folder.badge.plus") }
                Button {
                    if client.connected { showImporter = true }
                    else { errorText = "还没连车机。先回首页连接车机，再上传文件。" }
                } label: { Image(systemName: "arrow.up.circle.fill") }
            }
        }
        .task { await reload() }
        .sheet(isPresented: $showImporter) {
            DocumentPicker(contentTypes: [.item], allowsMultipleSelection: false) { urls in
                if let url = urls.first { upload(url) }
                else { errorText = "没有选文件，点右上角上传按钮再选一次。" }
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(url: item.url)
        }
        .alert("新建文件夹", isPresented: $showNewFolder) {
            TextField("文件夹名", text: $newFolderName)
            Button("取消", role: .cancel) { newFolderName = "" }
            Button("创建") {
                let name = newFolderName.trimmingCharacters(in: .whitespaces)
                newFolderName = ""
                guard !name.isEmpty else { return }
                Task {
                    try? await client.makeDirectory(path: join(path, name))
                    await reload()
                }
            }
        }
        .confirmationDialog("删除 \(deleteTarget?.name ?? "")？",
                            isPresented: Binding(get: { deleteTarget != nil },
                                                 set: { if !$0 { deleteTarget = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let target = deleteTarget {
                    Task {
                        try? await client.deleteRemote(path: join(path, target.name),
                                                       isDirectory: target.isDirectory)
                        await reload()
                    }
                }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        }
    }

    private var pathBar: some View {
        GlassCard(cornerRadius: 18) {
            HStack(spacing: 10) {
                Button {
                    if path != "/" {
                        path = (path as NSString).deletingLastPathComponent
                        if path.isEmpty { path = "/" }
                        Task { await reload() }
                    }
                } label: {
                    Image(systemName: "chevron.left.circle.fill").font(.title3)
                }
                .disabled(path == "/")
                Text(path)
                    .font(.system(.subheadline, design: .monospaced))
                    .lineLimit(1).truncationMode(.head)
                Spacer()
                Button { Task { await reload() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private func join(_ dir: String, _ name: String) -> String {
        dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }

    private func reload() async {
        loading = true
        errorText = ""
        do {
            files = try await client.listDirectory(path)
        } catch {
            errorText = error.localizedDescription
            files = []
        }
        loading = false
    }

    private func tap(_ file: RemoteFile) {
        if file.isDirectory {
            path = join(path, file.name)
            Task { await reload() }
        } else {
            download(file)
        }
    }

    private func download(_ file: RemoteFile) {
        Task {
            do {
                let url = try await client.downloadFile(remotePath: join(path, file.name),
                                                        expectedSize: file.size)
                shareItem = ShareItem(url: url)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func upload(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: tmp)
        var copied = false
        do { try FileManager.default.copyItem(at: url, to: tmp); copied = true } catch { copied = false }
        if scoped { url.stopAccessingSecurityScopedResource() }
        guard copied else {
            errorText = "读取文件失败"
            return
        }
        Task {
            do {
                try await client.uploadFile(fileURL: tmp, toDirectory: path)
                await reload()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - 系统文件选择器（UIKit，最稳）

struct DocumentPicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onPick: ([URL]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: DocumentPicker
        init(parent: DocumentPicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.onPick(urls)
            parent.dismiss()
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onPick([])
            parent.dismiss()
        }
    }
}
