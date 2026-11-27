import Foundation
import WebKit
import AppKit

/// Google Keep 后台连接与登录状态
enum KeepLoginState: Equatable {
    case checking
    case loggedIn
    case loggedOut
}

/// 基于原生 WKWebView 后台容器的 Keep 保存服务
/// 特点：完全独立于外部 Chrome/Safari 浏览器，支持文字与图片附件的后台静默保存，内置断网自动重连与休眠唤醒复活机制
final class WebKitKeepService: NSObject, KeepServiceProtocol, WKNavigationDelegate, WKUIDelegate {
    static let shared = WebKitKeepService()

    private var webView: WKWebView!
    private var isPageLoaded = false
    private var retryCount = 0
    private var retryWorkItem: DispatchWorkItem?
    private var pendingReadyCallbacks: [(KeepLoginState) -> Void] = []

    /// 待通过 WKUIDelegate.runOpenPanelWith 静默注入给 Google Keep 的临时图片文件路径
    private var pendingUploadURLs: [URL] = []

    // 标准桌面 Safari User-Agent，确保 Google 允许正常登录而不触发 disallowed_useragent
    static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    var loginState: KeepLoginState = .checking {
        didSet {
            if oldValue != loginState {
                let desc: String
                switch loginState {
                case .checking: desc = "检测中 🟡"
                case .loggedIn: desc = "已登录 🟢"
                case .loggedOut: desc = "未登录 🔴"
                }
                NSLog("[WebKitKeepService] Google Keep 状态变更为: %@", desc)
                NotificationCenter.default.post(name: NSNotification.Name("KeepLoginStateChanged"), object: loginState)
            }
            if loginState != .checking {
                flushPendingReadyCallbacks(with: loginState)
            }
        }
    }

    var isLoggedIn: Bool {
        get { loginState == .loggedIn }
        set { loginState = newValue ? .loggedIn : .loggedOut }
    }

    private override init() {
        super.init()
        setupBackgroundWebView()
        observeSystemWake()
    }

    private func setupBackgroundWebView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.default()

        // 创建不可见的后台 WebView
        self.webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: config)
        self.webView.customUserAgent = WebKitKeepService.desktopUserAgent
        self.webView.navigationDelegate = self
        self.webView.uiDelegate = self

        loadKeepPage()
    }

    private func observeSystemWake() {
        // 监听 Mac 休眠唤醒：休眠过夜后网络与后台 WebContent 容易断连，唤醒后静默健康检查并恢复
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func handleSystemDidWake() {
        NSLog("[WebKitKeepService] 检测到系统唤醒，2.5 秒后静默刷新后台 Keep 连接")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.retryCount = 0
            self?.loadKeepPage()
        }
    }

    func loadKeepPage() {
        retryWorkItem?.cancel()
        retryWorkItem = nil
        if loginState != .loggedIn {
            loginState = .checking
        }
        if let url = URL(string: "https://keep.google.com") {
            let request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 30)
            self.webView.load(request)
        }
    }

    func reload() {
        retryCount = 0
        loadKeepPage()
    }

    /// 唤起浮窗时在后台静默预热展开 Keep 记事框，充分利用用户打字时间，让按 ⌘+Enter 时 0ms 展开等待
    func prewarmComposer() {
        guard loginState == .loggedIn, isPageLoaded, !webView.isLoading else { return }
        let prewarmJS = """
        (function() {
            var activeBody = document.querySelector('div[contenteditable="true"][role="textbox"][aria-label*="记事"], div[contenteditable="true"][role="textbox"][aria-label*="Note"], div[contenteditable="true"][role="textbox"][aria-label*="memo"]');
            if (activeBody) return;
            var promptBox = document.querySelector('[placeholder*="添加记事"], [placeholder*="Take a note"], [placeholder*="记事"], div[role="button"][aria-label*="记事"], div[role="button"][aria-label*="Take a note"], div[contenteditable="true"]');
            if (promptBox) promptBox.click();
        })();
        """
        webView.evaluateJavaScript(prewarmJS, completionHandler: nil)
    }

    private func scheduleAutoRetry(reason: String) {
        retryWorkItem?.cancel()
        // 指数退避：3s -> 6s -> 12s -> 30s，避免断网时高频重试
        let delays: [TimeInterval] = [3, 6, 12, 30]
        let delay = delays[min(retryCount, delays.count - 1)]
        retryCount += 1

        NSLog("[WebKitKeepService] %@，将在 %.0f 秒后自动重试加载 Keep（第 %d 次）", reason, delay, retryCount)
        let work = DispatchWorkItem { [weak self] in
            self?.loadKeepPage()
        }
        retryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func flushPendingReadyCallbacks(with state: KeepLoginState) {
        guard !pendingReadyCallbacks.isEmpty else { return }
        let callbacks = pendingReadyCallbacks
        pendingReadyCallbacks.removeAll()
        for cb in callbacks {
            cb(state)
        }
    }

    /// 若后台页面尚未就绪，先自动尝试加载并等待结果（最多 8 秒），避免启动或唤醒瞬间的假性未登录
    private func ensureReady(timeout: TimeInterval = 8.0, completion: @escaping (KeepLoginState) -> Void) {
        let currentUrl = webView.url?.absoluteString ?? ""
        if loginState == .loggedIn && isPageLoaded && currentUrl.contains("keep.google.com") && !webView.isLoading {
            completion(.loggedIn)
            return
        }
        if loginState == .loggedOut && currentUrl.contains("accounts.google.com") {
            completion(.loggedOut)
            return
        }

        // 正在加载或之前加载失败：触发加载并等待回调
        pendingReadyCallbacks.append(completion)
        if !webView.isLoading {
            loadKeepPage()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self = self, !self.pendingReadyCallbacks.isEmpty else { return }
            self.flushPendingReadyCallbacks(with: self.loginState)
        }
    }

    // MARK: - WKNavigationDelegate
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let currentUrl = webView.url?.absoluteString ?? ""
        NSLog("[WebKitKeepService] 后台 Keep 页面载入完成: %@", currentUrl)

        if currentUrl.contains("accounts.google.com") || currentUrl.contains("signin") {
            self.isPageLoaded = false
            self.retryCount = 0
            self.loginState = .loggedOut
        } else if currentUrl.contains("keep.google.com") {
            self.isPageLoaded = true
            self.retryCount = 0
            self.loginState = .loggedIn
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        // 忽略因新请求取消旧请求触发的 NSURLErrorCancelled (-999)
        if nsError.code == NSURLErrorCancelled { return }
        self.isPageLoaded = false
        // 网络或代理瞬断绝不误判为未登录，保持 checking 并自动重连
        if self.loginState != .loggedOut {
            self.loginState = .checking
        }
        scheduleAutoRetry(reason: "后台 Keep 首次连接失败 (\(error.localizedDescription))")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        self.isPageLoaded = false
        scheduleAutoRetry(reason: "后台 Keep 页面加载中断 (\(error.localizedDescription))")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // 后台 WebContent 进程被 macOS 内存回收或休眠终止时自动复活
        self.isPageLoaded = false
        self.loginState = .checking
        NSLog("[WebKitKeepService] 检测到后台 WebContent 进程被系统回收，正在自动复活...")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.retryCount = 0
            self?.loadKeepPage()
        }
    }

    // MARK: - WKUIDelegate（静默拦截 Google Keep 文件选择弹窗并注入粘贴的图片）
    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping ([URL]?) -> Void
    ) {
        guard !pendingUploadURLs.isEmpty else {
            completionHandler(nil)
            return
        }

        if parameters.allowsMultipleSelection {
            let urls = pendingUploadURLs
            pendingUploadURLs.removeAll()
            NSLog("[WebKitKeepService] 静默注入 %d 张图片到 Google Keep 文件上传控件", urls.count)
            completionHandler(urls)
        } else {
            let first = pendingUploadURLs.removeFirst()
            NSLog("[WebKitKeepService] 静默注入单张图片到 Google Keep 文件上传控件: %@", first.lastPathComponent)
            completionHandler([first])
        }
    }

    // MARK: - 临时图片文件管理
    private func stageTempImages(_ images: [NoteAttachment]) -> [URL] {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("KeepCaptureUploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        var urls: [URL] = []
        for img in images {
            let fileURL = tempDir.appendingPathComponent("\(img.id.uuidString)_\(img.filename)")
            do {
                try img.data.write(to: fileURL, options: .atomic)
                urls.append(fileURL)
            } catch {
                NSLog("[WebKitKeepService] 写入临时图片失败: %@", error.localizedDescription)
            }
        }
        return urls
    }

    private func cleanupTempImages(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - KeepServiceProtocol 保存接口
    func saveNote(text: String, images: [NoteAttachment], completion: @escaping (Result<Void, KeepError>) -> Void) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else {
            completion(.failure(.emptyContent))
            return
        }

        ensureReady { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .loggedOut:
                completion(.failure(.notLoggedIn))
            case .checking:
                completion(.failure(.networkError("正在连接 Google Keep，请确认网络/代理正常后重试")))
            case .loggedIn:
                self.performSaveInWebView(text: text, images: images, completion: completion)
            }
        }
    }

    private func performSaveInWebView(text: String, images: [NoteAttachment], completion: @escaping (Result<Void, KeepError>) -> Void) {
        let startTime = CFAbsoluteTimeGetCurrent()
        // 保存期间临时豁免 macOS App Nap 与后台定时器节流
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "KeepCapture saving note to Google Keep"
        )

        let stagedURLs = stageTempImages(images)
        if !images.isEmpty && stagedURLs.isEmpty {
            ProcessInfo.processInfo.endActivity(activity)
            completion(.failure(.scriptExecutionFailed("临时图片准备失败")))
            return
        }
        self.pendingUploadURLs = stagedURLs

        let asyncScript = """
        return new Promise(async (resolve, reject) => {
            try {
                const findNoteBody = () => {
                    return document.querySelector('div[contenteditable="true"][role="textbox"][aria-label*="记事"], div[contenteditable="true"][role="textbox"][aria-label*="Note"], div[contenteditable="true"][role="textbox"][aria-label*="memo"]')
                        || document.querySelector('div[contenteditable="true"][role="textbox"]');
                };

                // 1. 查找记事输入框（若已通过 prewarmComposer 预热展开则 0ms 直接命中）
                let noteBody = findNoteBody();

                if (!noteBody) {
                    const promptBox = document.querySelector('[placeholder*="添加记事"]')
                        || document.querySelector('[placeholder*="Take a note"]')
                        || document.querySelector('[placeholder*="记事"]')
                        || document.querySelector('div[role="button"][aria-label*="记事"]')
                        || document.querySelector('div[role="button"][aria-label*="Take a note"]')
                        || document.querySelector('div[contenteditable="true"]');

                    if (!promptBox) {
                        resolve({ success: false, error: '未找到 Google Keep 记事输入框，请稍候重试' });
                        return;
                    }

                    promptBox.click();

                    // 按 20ms 高频检测 DOM 展开就绪，替代原来的 280ms 固定死等
                    const expandDeadline = Date.now() + 600;
                    while (Date.now() < expandDeadline) {
                        await new Promise(r => setTimeout(r, 20));
                        noteBody = findNoteBody();
                        if (noteBody) break;
                    }

                    if (!noteBody) {
                        const allEditable = document.querySelectorAll('div[contenteditable="true"]');
                        if (allEditable.length > 0) {
                            noteBody = allEditable[allEditable.length - 1];
                        }
                    }
                }

                if (!noteBody) {
                    resolve({ success: false, error: '记事输入框未能成功展开' });
                    return;
                }

                // 2. 若有文字内容，先填入文字
                if (text && text.length > 0) {
                    noteBody.focus();
                    const inserted = document.execCommand('insertText', false, text);
                    if (!inserted) {
                        noteBody.innerText = text;
                    }
                    noteBody.dispatchEvent(new Event('input', { bubbles: true }));
                    noteBody.dispatchEvent(new Event('change', { bubbles: true }));
                    await new Promise(r => setTimeout(r, 20));
                }

                // 3. 若有图片附件，调用 Google Keep 原生“添加图片”按钮触发 WKUIDelegate 静默文件注入（零 Base64 传输开销）
                if (imageCount > 0) {
                    const initialImgCount = document.querySelectorAll('img').length;

                    const allButtons = Array.from(document.querySelectorAll('div[role="button"], button'));
                    const addImgBtn = allButtons.find(b => {
                        const rect = b.getBoundingClientRect();
                        if (rect.width === 0 || rect.height === 0) return false;
                        const aria = (b.getAttribute('aria-label') || '').toLowerCase();
                        const tooltip = (b.getAttribute('data-tooltip') || '').toLowerCase();
                        const isAddImg = aria.includes('添加图片') || aria.includes('add image')
                            || tooltip.includes('添加图片') || tooltip.includes('add image');
                        const isNewNoteBtn = aria.includes('新建') || aria.includes('new note');
                        return isAddImg && !isNewNoteBtn;
                    });

                    if (!addImgBtn) {
                        resolve({ success: false, error: '未找到 Google Keep 添加图片按钮，请稍候重试' });
                        return;
                    }

                    addImgBtn.click();

                    // 按 80ms 轮询等待图片上传渲染完毕（原为 250ms）
                    const deadline = Date.now() + 15000;
                    let uploaded = false;
                    while (Date.now() < deadline) {
                        await new Promise(r => setTimeout(r, 80));
                        const currentImgs = document.querySelectorAll('img').length;
                        const hasProgress = document.querySelector('[role="progressbar"]') !== null;
                        if (currentImgs >= initialImgCount + imageCount && !hasProgress) {
                            uploaded = true;
                            break;
                        }
                    }

                    if (!uploaded) {
                        if (document.querySelectorAll('img').length <= initialImgCount) {
                            resolve({ success: false, error: '图片上传超时，请检查网络连接后重试' });
                            return;
                        }
                    }
                    await new Promise(r => setTimeout(r, 180));
                }

                // 4. 点击“关闭”按钮提交保存
                const buttons = Array.from(document.querySelectorAll('div[role="button"]'));
                const closeBtn = buttons.find(b => {
                    const t = (b.innerText || b.textContent || '').trim();
                    const aria = b.getAttribute('aria-label') || '';
                    return t === '关闭' || t === 'Close' || aria.includes('关闭') || aria.includes('Close');
                });

                if (closeBtn) {
                    closeBtn.click();
                } else {
                    noteBody.blur();
                    document.body.click();
                }

                resolve({ success: true });
            } catch (e) {
                resolve({ success: false, error: e.toString() });
            }
        });
        """

        webView.callAsyncJavaScript(
            asyncScript,
            arguments: ["text": text, "imageCount": images.count],
            in: nil,
            in: .page
        ) { [weak self] result in
            DispatchQueue.main.async {
                ProcessInfo.processInfo.endActivity(activity)
                self?.pendingUploadURLs.removeAll()
                self?.cleanupTempImages(stagedURLs)

                let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
                switch result {
                case .success(let value):
                    if let dict = value as? [String: Any], let success = dict["success"] as? Bool, success {
                        NSLog("[WebKitKeepService] 保存完成（耗时 %d ms），文字：%d 字，图片：%d 张", elapsedMs, text.count, images.count)
                        completion(.success(()))
                    } else if let dict = value as? [String: Any], let err = dict["error"] as? String {
                        completion(.failure(.scriptExecutionFailed(err)))
                    } else {
                        completion(.failure(.scriptExecutionFailed("保存响应格式异常")))
                    }
                case .failure(let error):
                    completion(.failure(.scriptExecutionFailed(error.localizedDescription)))
                }
            }
        }
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}
