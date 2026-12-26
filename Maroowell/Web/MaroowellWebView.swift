import SwiftUI
import WebKit
import Supabase

struct MaroowellWebView: View {
    @EnvironmentObject private var sessionViewModel: SessionViewModel
    let title: String
    let path: String

    var body: some View {
        if let session = sessionViewModel.session, Self.isNative(path) {
            nativeDestination(session: session)
        } else {
            MaroowellEmbeddedWebView(title: title, path: path)
        }
    }

    private static func isNative(_ raw: String) -> Bool {
        // Driver's read-only route viewer must use the complete web map renderer,
        // not the native route-editor workspace.
        if AppAccessPolicy.basePath(raw) == "/coupangRouteMap.html",
           URLComponents(string: "https://maroowell.com" + raw)?.queryItems?.contains(where: {
               $0.name == "mw_app" && $0.value == "1"
           }) == true {
            return false
        }
        switch AppAccessPolicy.basePath(raw) {
        case "/zipcode_search", "/coupangRouteMap.html", "/coupang_camp_map", "/coupang_freshbag",
             "/cleansing_history", "/maroowell_route_info", "/maroowell_route", "/dragon_car_index",
             "/dragon_car_schedule", "/admin_access.html", "/maroowell_push":
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private func nativeDestination(session: AppSession) -> some View {
        switch AppAccessPolicy.basePath(path) {
        case "/zipcode_search":
            ZipcodeBoundaryMapView(session: session)
        case "/coupangRouteMap.html":
            RouteEditorMapWorkspace(session: session)
        case "/coupang_camp_map":
            CampMapView(session: session)
        case "/coupang_freshbag":
            FreshbagStatusView(session: session)
        case "/cleansing_history":
            CleansingHistoryView(session: session)
        case "/maroowell_route_info":
            RouteInfoView(session: session)
        case "/maroowell_route":
            RoutePriceView(session: session)
        case "/dragon_car_index":
            DragonCarView(session: session)
        case "/dragon_car_schedule":
            DragonScheduleView(session: session)
        case "/admin_access.html":
            AdminApprovalView(session: session)
        case "/maroowell_push":
            PushConsoleView(session: session)
        default:
            MaroowellEmbeddedWebView(title: title, path: path)
        }
    }
}

private struct MaroowellEmbeddedWebView: View {
    let title: String
    let path: String

    @State private var bridgePayload: String?
    @State private var loadError: String?

    var body: some View {
        Group {
            if let bridgePayload {
                MaroowellWKWebView(path: path, bridgePayload: bridgePayload)
                    .id(path)
            } else if let loadError {
                ContentUnavailableView(
                    "페이지를 준비하지 못했습니다",
                    systemImage: "exclamationmark.triangle.fill",
                    description: Text(loadError)
                )
            } else {
                VStack(spacing: 14) {
                    ProgressView()
                    Text("마루웰 페이지를 준비하는 중…")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MaroowellTheme.muted)
                }
            }
        }
        .background(MaroowellTheme.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: path) {
            await prepareBridgePayload()
        }
    }

    @MainActor
    private func prepareBridgePayload() async {
        loadError = nil
        do {
            let session = try await SupabaseService.shared.client.auth.session
            let user: [String: Any] = [
                "id": session.user.id.uuidString,
                "email": session.user.email ?? "",
                "aud": session.user.aud
            ]
            let payload: [String: Any] = [
                "access_token": session.accessToken,
                "refresh_token": session.refreshToken,
                "expires_at": session.expiresAt,
                "expires_in": session.expiresIn,
                "token_type": session.tokenType,
                "user": user
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [])
            bridgePayload = String(decoding: data, as: UTF8.self)
        } catch {
            loadError = "로그인 세션을 확인한 뒤 다시 시도해주세요."
        }
    }
}

private struct MaroowellWKWebView: UIViewRepresentable {
    let path: String
    let bridgePayload: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        configuration.userContentController.addUserScript(
            WKUserScript(source: WebSessionBridgePolicy.bridgeJavaScript(payload: bridgePayload),
                         injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        configuration.userContentController.addUserScript(
            WKUserScript(source: WebSessionBridgePolicy.chromeJavaScript(),
                         injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.keyboardDismissMode = .interactive
        context.coordinator.load(path: path, in: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.loadedPath != path else { return }
        context.coordinator.load(path: path, in: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var loadedPath: String?

        private func presentDialog(message: String, confirm: Bool, completion: @escaping (Bool) -> Void) {
            let alert = UIAlertController(title: "마루웰", message: message, preferredStyle: .alert)
            if confirm {
                alert.addAction(UIAlertAction(title: "취소", style: .cancel) { _ in completion(false) })
            }
            alert.addAction(UIAlertAction(title: confirm ? "전송" : "확인", style: .default) { _ in completion(true) })
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
                let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
                completion(false)
                return
            }
            var presenter = root
            while let presented = presenter.presentedViewController { presenter = presented }
            presenter.present(alert, animated: true)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (Bool) -> Void
        ) {
            presentDialog(message: message, confirm: true, completion: completionHandler)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping () -> Void
        ) {
            presentDialog(message: message, confirm: false) { _ in completionHandler() }
        }

        func load(path: String, in webView: WKWebView) {
            guard let url = WebSessionBridgePolicy.trustedURL(path: path) else { return }
            loadedPath = path
            webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 20))
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }

            guard WebSessionBridgePolicy.isTrusted(url) else {
                if navigationAction.targetFrame?.isMainFrame != false,
                   navigationAction.navigationType == .linkActivated,
                   ["https", "tel", "mailto"].contains(url.scheme?.lowercased() ?? ""),
                   url.user == nil, url.password == nil {
                    UIApplication.shared.open(url)
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        // Recheck the final URL after server redirects, before WebKit commits a document.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            decisionHandler(WebSessionBridgePolicy.isTrusted(navigationResponse.response.url) ? .allow : .cancel)
        }
    }
}
