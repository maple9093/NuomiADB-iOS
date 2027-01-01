import SwiftUI
import QuickLook
import UniformTypeIdentifiers

struct ContentView: View {
    private static let webExtensions: Set<String> = ["glb", "gltf", "obj", "fbx", "stl", "ply", "dae"]
    private static let quickLookExtensions: Set<String> = ["usdz", "usd"]

    @StateObject private var controller = ViewerController()
    @State private var showingPicker = false
    @State private var modelURL: URL?
    @State private var modelName = ""
    @State private var autoRotate = false
    @State private var quickLookItem: QuickLookItem?
    @State private var alertText: String?

    var body: some View {
        ZStack {
            GlassBackground()

            if let modelURL {
                ViewerWebView(modelURL: modelURL, controller: controller) { message in
                    alertText = message
                }
                .ignoresSafeArea()

                VStack {
                    GlassCard(cornerRadius: 20) {
                        Text(modelName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                    }
                    .padding(.top, 8)
                    Spacer()
                    bottomBar
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            } else {
                homeCard
                    .padding(.horizontal, 24)
            }
        }
        .fileImporter(isPresented: $showingPicker,
                      allowedContentTypes: [.item],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                open(url)
            }
        }
        .onOpenURL { url in
            open(url)
        }
        .fullScreenCover(item: $quickLookItem) { item in
            QuickLookView(url: item.url)
                .ignoresSafeArea()
        }
        .alert("提示", isPresented: Binding(
            get: { alertText != nil },
            set: { if !$0 { alertText = nil } }
        )) {
            Button("知道了", role: .cancel) { alertText = nil }
        } message: {
            Text(alertText ?? "")
        }
    }

    private var homeCard: some View {
        GlassCard {
            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [.blue, .cyan, .purple],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 84, height: 84)
                        .shadow(color: .blue.opacity(0.35), radius: 16, x: 0, y: 8)
                    Image(systemName: "cube.transparent.fill")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Text("3D 查看")
                    .font(.largeTitle.weight(.bold))
                Button {
                    showingPicker = true
                } label: {
                    Label("打开文件", systemImage: "folder.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(LinearGradient(colors: [.blue, .cyan],
                                                   startPoint: .leading, endPoint: .trailing),
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .blue.opacity(0.35), radius: 12, x: 0, y: 6)
                }
                .buttonStyle(.plain)
                Text("支持 GLB · GLTF · OBJ · FBX · STL · PLY · DAE · USDZ")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(28)
        }
    }

    private var bottomBar: some View {
        GlassCard(cornerRadius: 32) {
            HStack(spacing: 14) {
                GlassBarButton(title: "打开", systemImage: "folder.fill") {
                    showingPicker = true
                }
                GlassBarButton(title: "复位", systemImage: "arrow.counterclockwise") {
                    controller.resetView()
                }
                GlassBarButton(title: "旋转", systemImage: "rotate.3d.fill", active: autoRotate) {
                    autoRotate.toggle()
                    controller.setAutoRotate(autoRotate)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    /// Validate the extension, copy the file into the sandbox, then show it.
    private func open(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "blend" {
            alertText = "BLEND 是源文件，这个 App 打不开。\n请在 Blender 里导出 GLB，再用这个 App 打开。"
            return
        }
        guard Self.webExtensions.contains(ext) || Self.quickLookExtensions.contains(ext) else {
            alertText = "不支持这个格式。\n支持：GLB、GLTF、OBJ、FBX、STL、PLY、DAE、USDZ。"
            return
        }
        guard let copied = copyIntoSandbox(url) else {
            alertText = "读不到这个文件，请换个文件再试。"
            return
        }
        autoRotate = false
        if Self.quickLookExtensions.contains(ext) {
            quickLookItem = QuickLookItem(url: copied)
        } else {
            modelName = copied.lastPathComponent
            modelURL = copied
        }
    }

    private func copyIntoSandbox(_ url: URL) -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModelViewer", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let destination = dir.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: destination)
            // Best effort: bring a sibling .mtl along for OBJ files.
            if url.pathExtension.lowercased() == "obj" {
                let mtl = url.deletingPathExtension().appendingPathExtension("mtl")
                let mtlDestination = dir.appendingPathComponent(mtl.lastPathComponent)
                try? FileManager.default.copyItem(at: mtl, to: mtlDestination)
            }
            return destination
        } catch {
            return nil
        }
    }
}

struct QuickLookItem: Identifiable {
    var url: URL
    var id: String { url.absoluteString }
}

/// Native QuickLook for USDZ/USD, which iOS renders itself.
struct QuickLookView: UIViewControllerRepresentable {
    var url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        context.coordinator.url = url
        controller.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController,
                               previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
