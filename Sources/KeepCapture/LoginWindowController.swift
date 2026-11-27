import AppKit
import WebKit

/// 专用于 Google 账号首次登录的原生网页窗口
/// 登录完成后自动检测并关闭，凭证永久保存在 WKWebsiteDataStore.default() 中
final class LoginWindowController: NSWindowController, WKNavigationDelegate {
    static let shared = LoginWindowController()

    private var webView: WKWebView!
    private let statusLabel = NSTextField(labelWithString: "正在加载 Google 登录页面...")

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "登录 Google Keep"
        window.center()
        window.isReleasedWhenClosed = false

        super.init(window: window)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let window = self.window else { return }
        let container = NSView(frame: window.contentView!.bounds)
        container.autoresizingMask = [.width, .height]
        window.contentView = container

        // 1. 顶部提示条
        statusLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = .labelColor
        statusLabel.alignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(statusLabel)

        // 2. 网页视图配置
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.default()

        webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = WebKitKeepService.desktopUserAgent
        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)

        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            statusLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),

            webView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 10),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    func showLoginWindow() {
        statusLabel.textColor = .labelColor
        statusLabel.stringValue = "请登录您的 Google 账号，登录成功后窗口将自动关闭。"

        if let url = URL(string: "https://accounts.google.com/ServiceLogin?continue=https://keep.google.com") {
            webView.load(URLRequest(url: url))
        }

        self.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - WKNavigationDelegate
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let currentUrl = webView.url?.absoluteString ?? ""
        NSLog("[LoginWindowController] 登录窗口加载完成: %@", currentUrl)

        // 检测到已跳转进入 Google Keep 主站
        if currentUrl.contains("keep.google.com") && !currentUrl.contains("accounts.google.com") {
            statusLabel.textColor = .systemGreen
            statusLabel.stringValue = "✓ 登录成功！正在启动后台同步，窗口即将关闭..."
            
            WebKitKeepService.shared.isLoggedIn = true
            WebKitKeepService.shared.reload()

            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.close()
            }
        }
    }

    /// 退出登录 / 清理本地登录会话
    static func signOut(completion: @escaping () -> Void) {
        let dataStore = WKWebsiteDataStore.default()
        dataStore.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let googleRecords = records.filter { $0.displayName.contains("google") }
            dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: googleRecords) {
                WebKitKeepService.shared.isLoggedIn = false
                WebKitKeepService.shared.reload()
                completion()
            }
        }
    }
}
