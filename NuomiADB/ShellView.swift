import SwiftUI
import Photos
import UIKit

struct ShellView: View {
    @EnvironmentObject var client: ADBClient
    @State private var command = ""
    @State private var output = ""
    @State private var busy = false
    @State private var screenshotImage: UIImage?
    @State private var screenshotURL: URL?
    @State private var shareItem: ShareItem?
    @State private var showRebootConfirm = false
    @State private var saveMessage = ""

    private let quickCommands: [(String, String)] = [
        ("设备信息", "getprop ro.product.model; getprop ro.build.version.release"),
        ("已装应用", "pm list packages -3"),
        ("存储空间", "df /sdcard"),
        ("内存", "cat /proc/meminfo | head -3"),
        ("IP 地址", "ip addr show wlan0 | grep 'inet '"),
        ("当前界面", "dumpsys window windows | grep -E 'mCurrentFocus|mFocusedApp'"),
    ]

    var body: some View {
        ZStack {
            GlassBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    toolsCard
                    if let screenshotImage {
                        screenshotCard(screenshotImage)
                    }
                    quickCard
                    commandCard
                    if !output.isEmpty {
                        GlassCard(cornerRadius: 18) {
                            ScrollView([.vertical, .horizontal]) {
                                Text(output)
                                    .font(.system(.footnote, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(14)
                            }
                            .frame(maxHeight: 360)
                        }
                    }
                }
                .padding(20)
            }
        }
        .navigationTitle("Shell")
        .navigationBarTitleDisplayMode(.large)
        .sheet(item: $shareItem) { item in ShareSheet(url: item.url) }
        .confirmationDialog("确定重启车机？", isPresented: $showRebootConfirm, titleVisibility: .visible) {
            Button("重启", role: .destructive) {
                Task {
                    _ = try? await client.reboot()
                    client.disconnect()
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var toolsCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                Text("常用工具").font(.headline)
                HStack(spacing: 12) {
                    toolButton("车机截图", "camera.fill", [.blue, .cyan]) { takeScreenshot() }
                    toolButton("查看日志", "list.bullet.rectangle.fill", [.purple, .indigo]) {
                        run(label: "logcat -d -t 200") { try await client.logcatTail() }
                    }
                    toolButton("重启车机", "arrow.clockwise.circle.fill", [.orange, .red]) {
                        showRebootConfirm = true
                    }
                }
                if !saveMessage.isEmpty {
                    Text(saveMessage).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(18)
        }
    }

    private func toolButton(_ title: String, _ icon: String, _ colors: [Color],
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    Circle().fill(LinearGradient(colors: colors,
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 46, height: 46)
                    Image(systemName: icon).foregroundStyle(.white)
                        .font(.system(size: 19, weight: .semibold))
                }
                Text(title).font(.caption).foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
        }
        .disabled(busy)
    }

    private func screenshotCard(_ image: UIImage) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("车机截图").font(.headline)
                Image(uiImage: image)
                    .resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                HStack(spacing: 12) {
                    Button("保存到相册") { saveToPhotos(image) }
                        .buttonStyle(PrimaryButtonStyle(colors: [.blue, .cyan]))
                    Button("分享") {
                        if let screenshotURL { shareItem = ShareItem(url: screenshotURL) }
                    }
                    .buttonStyle(PrimaryButtonStyle(colors: [.purple, .pink]))
                }
            }
            .padding(18)
        }
    }

    private var quickCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("快捷命令").font(.headline).padding(.horizontal, 4)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 10) {
                ForEach(quickCommands, id: \.0) { item in
                    Button(item.0) {
                        command = item.1
                        run(label: item.1) { try await client.shell(item.1) }
                    }
                    .font(.subheadline)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(.white.opacity(0.7), lineWidth: 1))
                    .foregroundStyle(.primary)
                    .disabled(busy)
                }
            }
        }
    }

    private var commandCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("执行命令").font(.headline)
                HStack(spacing: 10) {
                    TextField("如 pm list packages", text: $command)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(12)
                        .background(.white.opacity(0.55),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .onSubmit { runCurrent() }
                    Button {
                        runCurrent()
                    } label: {
                        if busy { ProgressView() }
                        else { Image(systemName: "play.fill") }
                    }
                    .font(.headline).foregroundStyle(.white)
                    .frame(width: 52, height: 48)
                    .background(LinearGradient(colors: [.teal, .green],
                                               startPoint: .leading, endPoint: .trailing),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .disabled(busy || command.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(18)
        }
    }

    private func runCurrent() {
        let cmd = command.trimmingCharacters(in: .whitespaces)
        guard !cmd.isEmpty else { return }
        run(label: cmd) { try await client.shell(cmd) }
    }

    private func run(label: String, _ work: @escaping () async throws -> String) {
        busy = true
        output = "$ \(label)\n执行中…"
        Task {
            do {
                let out = try await work()
                output = "$ \(label)\n" + (out.isEmpty ? "（无输出）" : out)
            } catch {
                output = "$ \(label)\n错误：\(error.localizedDescription)"
            }
            busy = false
        }
    }

    private func takeScreenshot() {
        busy = true
        saveMessage = ""
        Task {
            do {
                let data = try await client.screenshot()
                screenshotImage = UIImage(data: data)
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("车机截图_\(Int(Date().timeIntervalSince1970)).png")
                try data.write(to: url)
                screenshotURL = url
            } catch {
                output = "截图错误：\(error.localizedDescription)"
            }
            busy = false
        }
    }

    private func saveToPhotos(_ image: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in saveMessage = "没有相册权限，请在系统设置里允许" }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { success, error in
                Task { @MainActor in
                    saveMessage = success ? "已保存到相册" : "保存失败：\(error?.localizedDescription ?? "")"
                }
            }
        }
    }
}
