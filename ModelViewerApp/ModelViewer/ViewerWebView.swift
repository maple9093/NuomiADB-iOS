import SwiftUI
import WebKit

/// Serves the bundled three.js viewer and the user's model file to the
/// WKWebView under a private "mv://" scheme, so everything works offline.
final class ViewerSchemeHandler: NSObject, WKURLSchemeHandler {
    /// Directory containing the copied model file (and maybe a sibling .mtl).
    var modelDirectory: URL?

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let path = url.path.removingPercentEncoding ?? url.path
        var fileURL: URL?
        if path.hasPrefix("/model/") {
            let name = (path as NSString).lastPathComponent
            if let dir = modelDirectory {
                let candidate = dir.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    fileURL = candidate
                }
            }
        } else {
            // Bundled viewer files live in the "viewer" folder of the app bundle.
            let relative = String(path.drop(while: { $0 == "/" }))
            if let resourceURL = Bundle.main.resourceURL {
                let candidate = resourceURL.appendingPathComponent("viewer")
                    .appendingPathComponent(relative)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    fileURL = candidate
                }
            }
        }

        guard let file = fileURL, let data = try? Data(contentsOf: file) else {
            let response = HTTPURLResponse(url: url, statusCode: 404,
                                           httpVersion: nil, headerFields: nil)!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didFinish()
            return
        }
        let mime: String
        switch file.pathExtension.lowercased() {
        case "html": mime = "text/html; charset=utf-8"
        case "js": mime = "text/javascript; charset=utf-8"
        case "json", "gltf": mime = "application/json"
        case "png": mime = "image/png"
        case "jpg", "jpeg": mime = "image/jpeg"
        case "mtl", "obj", "dae": mime = "text/plain; charset=utf-8"
        default: mime = "application/octet-stream"
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": mime,
                                                      "Content-Length": "\(data.count)"])!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

/// Lets the SwiftUI buttons drive the viewer page.
final class ViewerController: ObservableObject {
    weak var webView: WKWebView?
    let schemeHandler = ViewerSchemeHandler()

    func resetView() {
        webView?.evaluateJavaScript("window.resetView && window.resetView()")
    }

    func setAutoRotate(_ on: Bool) {
        webView?.evaluateJavaScript("window.setAutoRotate && window.setAutoRotate(\(on))")
    }
}

struct ViewerWebView: UIViewRepresentable {
    /// Copied model file inside the app sandbox.
    var modelURL: URL
    var controller: ViewerController
    var onError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onError: onError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(controller.schemeHandler, forURLScheme: "mv")
        config.userContentController.add(context.coordinator, name: "native")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        controller.webView = webView
        load(into: webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.loadedModelPath != modelURL.path {
            load(into: webView, coordinator: context.coordinator)
        }
    }

    private func load(into webView: WKWebView, coordinator: Coordinator) {
        coordinator.loadedModelPath = modelURL.path
        controller.schemeHandler.modelDirectory = modelURL.deletingLastPathComponent()
        let ext = modelURL.pathExtension.lowercased()
        var components = URLComponents()
        components.scheme = "mv"
        components.host = "app"
        components.path = "/viewer.html"
        components.queryItems = [
            URLQueryItem(name: "model", value: "mv://app/model/\(modelURL.lastPathComponent)"),
            URLQueryItem(name: "ext", value: ext)
        ]
        if let url = components.url {
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var loadedModelPath: String?
        var onError: (String) -> Void

        init(onError: @escaping (String) -> Void) {
            self.onError = onError
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            if type == "error" {
                onError((body["message"] as? String) ?? "打开失败")
            }
        }
    }
}
