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

    private var backgroundWindow: NSWindow!
    private var webView: WKWebView!
    private var isPageLoaded = false
    private var retryCount = 0
    private var retryWorkItem: DispatchWorkItem?
    private var pendingReadyCallbacks: [(KeepLoginState) -> Void] = []

    /// 待通过 WKUIDelegate.runOpenPanelWith 静默注入给 Google Keep 的临时图片文件路径
    private var pendingUploadURLs: [URL] = []
    /// runOpenPanelWith 被 Keep 触发的累计次数（用于判断“添加图片”点击是否真正唤起了文件选择）
    private var openPanelInvocationCount = 0

    /// 串行保存队列与执行锁，防止快速连续提交时前后两条笔记在同一个 DOM 记事框中竞态合并
    private struct PendingSaveRequest {
        let title: String
        let body: String
        let images: [NoteAttachment]
        let completion: (Result<Void, KeepError>) -> Void
    }
    private var isSavingInProgress = false
    private var pendingSaveQueue: [PendingSaveRequest] = []
    /// 记录最近一次已提交的文本（正文或标题），用于精准识别“上一条尚未关闭的残留草稿”，避免把 Keep 占位文案误判为残留
    private var lastSavedText: String = ""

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

        // 创建挂载在不可见幕后窗口中的后台 WebView（确保支持原生 isTrusted 粘贴事件，且绝不抢占前台焦点）
        self.webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: config)
        self.webView.customUserAgent = WebKitKeepService.desktopUserAgent
        self.webView.navigationDelegate = self
        self.webView.uiDelegate = self

        let hostWindow = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 900, height: 700),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        hostWindow.alphaValue = 0.0
        hostWindow.ignoresMouseEvents = true
        hostWindow.collectionBehavior = [.stationary, .ignoresCycle]
        hostWindow.contentView = self.webView
        hostWindow.orderBack(nil)
        self.backgroundWindow = hostWindow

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
        guard loginState == .loggedIn, isPageLoaded, !webView.isLoading, !isSavingInProgress else { return }
        let prewarmJS = """
        (function() {
            const isFastDisplayed = (el) => {
                if (!el || !el.isConnected) return false;
                let cur = el;
                while (cur && cur !== document.documentElement) {
                    const style = window.getComputedStyle(cur);
                    if (style.display === 'none' || style.visibility === 'hidden') return false;
                    cur = cur.parentElement;
                }
                return true;
            };
            const activeBody = Array.from(document.querySelectorAll(
                'div[contenteditable="true"][role="textbox"][aria-label*="记事"], ' +
                'div[contenteditable="true"][role="textbox"][aria-label*="Note"], ' +
                'div[contenteditable="true"][role="textbox"][aria-label*="note"], ' +
                'div[contenteditable="true"][role="textbox"][aria-label*="memo"]'
            )).find(isFastDisplayed);
            if (activeBody) return;

            const promptBox = document.querySelector('[placeholder*="添加记事"], [placeholder*="Take a note"], [placeholder*="记事"], div[role="button"][aria-label*="记事"], div[role="button"][aria-label*="Take a note"], div[contenteditable="true"]');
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
        openPanelInvocationCount += 1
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
        let parsed = NoteContentParser.parse(text)
        guard !parsed.title.isEmpty || !parsed.body.isEmpty || !images.isEmpty else {
            completion(.failure(.emptyContent))
            return
        }

        let request = PendingSaveRequest(title: parsed.title, body: parsed.body, images: images, completion: completion)
        if isSavingInProgress {
            pendingSaveQueue.append(request)
            return
        }

        startSaveRequest(request)
    }

    private func startSaveRequest(_ request: PendingSaveRequest) {
        isSavingInProgress = true
        ensureReady { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .loggedOut:
                self.finishSaveRequest(request, result: .failure(.notLoggedIn), needsBackgroundCleanup: false)
            case .checking:
                self.finishSaveRequest(request, result: .failure(.networkError("正在连接 Google Keep，请确认网络/代理正常后重试")), needsBackgroundCleanup: false)
            case .loggedIn:
                self.performSaveInWebView(title: request.title, body: request.body, images: request.images) { [weak self] result in
                    let succeeded: Bool
                    switch result {
                    case .success, .failure(.textSavedImageFailed): succeeded = true
                    default: succeeded = false
                    }
                    self?.finishSaveRequest(request, result: result, needsBackgroundCleanup: succeeded)
                }
            }
        }
    }

    private func finishSaveRequest(_ request: PendingSaveRequest, result: Result<Void, KeepError>, needsBackgroundCleanup: Bool) {
        // 立即通知 UI 收起浮窗，不让后台收尾阻塞用户体验
        request.completion(result)

        if needsBackgroundCleanup {
            // 保持 isSavingInProgress = true，由 Swift 原生 GCD 定时轻轮询（避开 JS setTimeout 1000ms 节流，同时防止 WebContent 进程 12ms 后被冻结）
            pollComposerClosedInBackground(attempt: 0) { [weak self] in
                self?.releaseSaveLockAndDrainQueue()
            }
        } else {
            releaseSaveLockAndDrainQueue()
        }
    }

    private func releaseSaveLockAndDrainQueue() {
        isSavingInProgress = false
        if !pendingSaveQueue.isEmpty {
            let next = pendingSaveQueue.removeFirst()
            startSaveRequest(next)
        }
    }

    /// 共享 JS DOM 辅助片段（纯同步，零 setTimeout，严格校验真实可见尺寸与容器归属）
    private static let jsDomHelpers = """
    const isFastDisplayed = (el) => {
        if (!el || !el.isConnected) return false;
        let cur = el;
        while (cur && cur !== document.documentElement) {
            const style = window.getComputedStyle(cur);
            if (style.display === 'none' || style.visibility === 'hidden') return false;
            cur = cur.parentElement;
        }
        return true;
    };
    const isInHeaderOrNav = (el) => Boolean(el.closest('header, nav, [role="banner"], [role="navigation"], [role="search"]'));
    const getNoteText = (el) => el ? (el.textContent || '').replace(/\\u200B/g, '').trim() : '';
    const exactCloseLabels = ['关闭', '關閉', 'close', '完成', 'done'];
    const matchCloseButton = (b, strict) => {
        const t = (b.textContent || '').trim().toLowerCase();
        const aria = (b.getAttribute('aria-label') || '').trim().toLowerCase();
        let matched = exactCloseLabels.includes(t) || exactCloseLabels.includes(aria);
        if (!matched && !strict) {
            if (aria.includes('搜索') || aria.includes('search') || aria.includes('菜单') || aria.includes('menu')) return false;
            matched = aria.includes('关闭') || aria.includes('關閉') || aria.includes('close');
        }
        if (!matched) return false;
        return !isInHeaderOrNav(b) && isFastDisplayed(b);
    };
    const findCloseButton = (noteBody) => {
        let node = noteBody ? noteBody.parentElement : null;
        for (let d = 0; d < 12 && node && node !== document.body; d++) {
            const btns = node.querySelectorAll('div[role="button"], button');
            for (const b of btns) {
                if (matchCloseButton(b, true)) return b;
            }
            node = node.parentElement;
        }
        const allBtns = document.querySelectorAll('div[role="button"], button');
        for (const b of allBtns) { if (matchCloseButton(b, true)) return b; }
        for (const b of allBtns) { if (matchCloseButton(b, false)) return b; }
        return null;
    };
    const findNoteBody = () => {
        // 1. 优先匹配 Google Keep 新版富文本正文编辑器（.IZ65Hb-qJTHM-haAclf 内的正文区，注意其初始可能为 contenteditable="false"）
        const modernCandidates = document.querySelectorAll('.IZ65Hb-qJTHM-haAclf .IZ65Hb-vIzZGf-L9AdLc-haAclf');
        for (const el of modernCandidates) {
            if (!isInHeaderOrNav(el) && isFastDisplayed(el)) {
                // 确认它属于展开态的新建卡片（同卡片内存在可见的标题框或“关闭”按钮）
                const card = el.closest('.IZ65Hb-s2gQvd') || el.parentElement?.parentElement?.parentElement;
                if (card) {
                    const titleInCard = card.querySelector('div[contenteditable="true"][role="textbox"]');
                    if (titleInCard && isFastDisplayed(titleInCard)) return el;
                }
            }
        }
        // 2. 结构兜底：在可见标题框所在的展开卡片中，定位紧邻占位符（.fmcmS-LwH6nd）的正文容器
        const visibleTitle = Array.from(document.querySelectorAll(
            'div[contenteditable="true"][role="textbox"][aria-label*="标题"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="標題"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="Title"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="title"]'
        )).find(el => !isInHeaderOrNav(el) && isFastDisplayed(el));
        if (visibleTitle) {
            const card = visibleTitle.closest('.IZ65Hb-s2gQvd') || visibleTitle.parentElement?.parentElement;
            if (card) {
                const bodyArea = card.querySelector('.IZ65Hb-vIzZGf-L9AdLc-haAclf, .IZ65Hb-qJTHM-haAclf [tabindex="0"]');
                if (bodyArea && bodyArea !== visibleTitle && isFastDisplayed(bodyArea)) return bodyArea;
            }
        }
        // 3. 兼容旧版 Google Keep（正文框为 contenteditable="true"）
        const preferred = document.querySelectorAll(
            'div[contenteditable="true"][role="textbox"][aria-label*="记事"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="記事"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="Note"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="note"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="memo"]'
        );
        for (const el of preferred) {
            if (!isInHeaderOrNav(el) && isFastDisplayed(el)) return el;
        }
        const textboxes = document.querySelectorAll('div[contenteditable="true"][role="textbox"]');
        for (const el of textboxes) {
            if (isInHeaderOrNav(el) || !isFastDisplayed(el)) continue;
            const aria = (el.getAttribute('aria-label') || '').toLowerCase();
            if (!aria.includes('标题') && !aria.includes('標題') && !aria.includes('title')) return el;
        }
        return null;
    };
    const findNoteTitle = (noteBody) => {
        // 优先在当前展开记事卡片容器（.IZ65Hb-s2gQvd 或向上 8 层）内查找可见标题框
        if (noteBody) {
            const card = noteBody.closest('.IZ65Hb-s2gQvd');
            if (card) {
                const t = Array.from(card.querySelectorAll('div[contenteditable="true"][role="textbox"]'))
                    .find(el => !isInHeaderOrNav(el) && isFastDisplayed(el) && el !== noteBody);
                if (t) return t;
            }
            let node = noteBody.parentElement;
            for (let d = 0; d < 8 && node && node !== document.body; d++) {
                const boxes = Array.from(node.querySelectorAll('div[contenteditable="true"][role="textbox"]'))
                    .filter(el => !isInHeaderOrNav(el) && isFastDisplayed(el) && el !== noteBody);
                if (boxes.length >= 1) {
                    const labeled = boxes.find(el => {
                        const aria = (el.getAttribute('aria-label') || '').toLowerCase();
                        return aria.includes('标题') || aria.includes('標題') || aria.includes('title');
                    });
                    if (labeled) return labeled;
                    return boxes[0];
                }
                node = node.parentElement;
            }
        }
        const preferred = document.querySelectorAll(
            'div[contenteditable="true"][role="textbox"][aria-label*="标题"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="標題"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="Title"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="title"]'
        );
        for (const el of preferred) {
            if (!isInHeaderOrNav(el) && isFastDisplayed(el) && el !== noteBody) return el;
        }
        return null;
    };
    const findPromptBox = () => {
        const isActionShortcutButton = (el) => {
            const aria = (el.getAttribute('aria-label') || '').toLowerCase();
            return aria.includes('图片') || aria.includes('圖片') || aria.includes('image')
                || aria.includes('列表') || aria.includes('清單') || aria.includes('list')
                || aria.includes('绘图') || aria.includes('繪圖') || aria.includes('drawing')
                || aria.includes('新建含') || aria.includes('new list') || aria.includes('new note with');
        };
        // 1. 优先匹配“添加记事 / Take a note”语义的可见元素，严格排除“新建含图片/列表/绘图的记事”快捷按钮
        const selectors = [
            '[aria-label*="添加记事"]',
            '[aria-label*="新增記事"]',
            '[aria-label*="Take a note"]',
            '[placeholder*="添加记事"]',
            '[placeholder*="新增記事"]',
            '[placeholder*="Take a note"]',
            'div[contenteditable="true"][aria-label*="记事"]',
            'div[contenteditable="true"][aria-label*="記事"]',
            'div[contenteditable="true"][aria-label*="Note"]'
        ];
        for (const sel of selectors) {
            const list = document.querySelectorAll(sel);
            for (const el of list) {
                if (!isInHeaderOrNav(el) && !isActionShortcutButton(el) && isFastDisplayed(el)) return el;
            }
        }
        // 2. 按可见叶子节点提示文案精准匹配（Google Keep 收起态常为普通 div 文本“添加记事…”）
        const candidates = document.querySelectorAll('div, span');
        for (const el of candidates) {
            if (isInHeaderOrNav(el) || el.children.length > 0 || isActionShortcutButton(el)) continue;
            const t = (el.textContent || '').trim().toLowerCase();
            if (t.length > 0 && t.length <= 24 && (t.includes('添加记事') || t.includes('新增記事') || t.includes('take a note') || t === '记事…' || t === '记事...')) {
                if (isFastDisplayed(el)) return el;
            }
        }
        // 3. 最后兜底：从隐藏标题框向上找其可见外层容器
        const hiddenTitle = document.querySelector(
            'div[contenteditable="true"][role="textbox"][aria-label*="标题"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="標題"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="Title"], ' +
            'div[contenteditable="true"][role="textbox"][aria-label*="title"]'
        );
        if (hiddenTitle) {
            let cur = hiddenTitle.parentElement;
            for (let d = 0; d < 8 && cur && cur !== document.body; d++) {
                if (isFastDisplayed(cur)) return cur;
                cur = cur.parentElement;
            }
        }
        return null;
    };
    const triggerClose = (body, forceMouseEvents) => {
        const btn = findCloseButton(body);
        if (btn) {
            if (forceMouseEvents) {
                try {
                    btn.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, view: window }));
                    btn.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, cancelable: true, view: window }));
                } catch (_) {}
            }
            btn.click();
            return true;
        }
        if (body) {
            try {
                body.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', code: 'Escape', keyCode: 27, which: 27, bubbles: true, cancelable: true }));
                body.blur();
            } catch (_) {}
        }
        document.body.click();
        return false;
    };
    """

    /// 浮窗关闭后的后台保活与关闭确认：使用 Swift GCD（0 节流）每 50ms 探测一次，防止 WebContent 提前冻结并确保上一条彻底清空关闭
    private func pollComposerClosedInBackground(attempt: Int, completion: @escaping () -> Void) {
        let shouldForceRetry = (attempt == 3 || attempt == 6)
        let checkJS = """
        (function() {
            \(Self.jsDomHelpers)
            const body = findNoteBody();
            const titleEl = findNoteTitle(body);
            const bodyOpen = body && isFastDisplayed(body) && getNoteText(body).length > 0;
            const titleOpen = titleEl && isFastDisplayed(titleEl) && getNoteText(titleEl).length > 0;
            if (!bodyOpen && !titleOpen) {
                return 'CLEAN';
            }
            if (\(shouldForceRetry ? "true" : "false")) {
                triggerClose(body || titleEl, true);
            }
            return 'OPEN';
        })();
        """

        webView.evaluateJavaScript(checkJS) { [weak self] result, _ in
            guard let self = self else {
                completion()
                return
            }
            let state = result as? String ?? "CLEAN"
            if state == "CLEAN" || attempt >= 12 {
                // 确认关闭后，做一次 120ms 轻保活，确保 Keep 后台网络请求发出不被 WebKit 瞬间冻结
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    self?.webView.evaluateJavaScript("void 0", completionHandler: nil)
                    completion()
                }
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.pollComposerClosedInBackground(attempt: attempt + 1, completion: completion)
            }
        }
    }

    private func performSaveInWebView(title: String, body: String, images: [NoteAttachment], completion: @escaping (Result<Void, KeepError>) -> Void) {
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

        let finish: (Result<Void, KeepError>) -> Void = { [weak self] result in
            ProcessInfo.processInfo.endActivity(activity)
            self?.pendingUploadURLs.removeAll()
            self?.cleanupTempImages(stagedURLs)
            var textCommitted = false
            switch result {
            case .success, .failure(.textSavedImageFailed): textCommitted = true
            default: break
            }
            if textCommitted {
                let marker = body.trimmingCharacters(in: .whitespacesAndNewlines)
                self?.lastSavedText = marker.isEmpty ? title.trimmingCharacters(in: .whitespacesAndNewlines) : marker
                let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
                NSLog("[WebKitKeepService] 保存完成（耗时 %d ms），标题：%d 字，正文：%d 字，图片：%d 张", elapsedMs, title.count, body.count, images.count)
            }
            completion(result)
        }

        // 阶段 1：确保获得全新空白记事框（由 Swift GCD 驱动等待，彻底避免 JS setTimeout 1000ms 节流）
        prepareFreshComposer(attempt: 0) { [weak self] prepResult in
            guard let self = self else { return }
            switch prepResult {
            case .failure(let err):
                finish(.failure(err))
            case .success:
                // 阶段 2：写入标题与正文（纯同步 JS，< 5ms）
                self.injectText(title: title, body: body) { [weak self] injectResult in
                    guard let self = self else { return }
                    switch injectResult {
                    case .failure(let err):
                        finish(.failure(err))
                    case .success:
                        let closeAfter: (TimeInterval, Result<Void, KeepError>) -> Void = { [weak self] delay, outcome in
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                                guard let self = self else { return }
                                self.clickCloseComposer { closeResult in
                                    if case .failure = outcome { finish(outcome) } else { finish(closeResult) }
                                }
                            }
                        }
                        if images.isEmpty {
                            // 阶段 3：用 Swift GCD 精准等待 40ms 让 Google Keep 消化 input 事件，再点击当前卡片“关闭”按钮
                            closeAfter(0.04, .success(()))
                            return
                        }
                        // 阶段 2.5：上传图片；无论成败都关闭记事框，避免浮窗卡住且文字已被 Keep 自动保存却提示失败
                        let hasText = !title.isEmpty || !body.isEmpty
                        self.uploadImages(images) { uploadResult in
                            switch uploadResult {
                            case .success:
                                closeAfter(0.15, .success(()))
                            case .failure(let err):
                                let msg: String
                                if case .scriptExecutionFailed(let m) = err { msg = m } else { msg = err.localizedDescription }
                                closeAfter(0.05, hasText ? .failure(.textSavedImageFailed(msg)) : .failure(err))
                            }
                        }
                    }
                }
            }
        }
    }

    /// 阶段 1：同步检测并准备干净的空白记事框；若检测到残留旧内容则先关闭，若未展开则点击展开，用 Swift GCD 40ms 步进重试
    private func prepareFreshComposer(attempt: Int, completion: @escaping (Result<Void, KeepError>) -> Void) {
        let js = """
        \(Self.jsDomHelpers)
        const isPlaceholderText = (t) => {
            if (!t) return true;
            const lower = t.toLowerCase();
            return lower === '添加记事' || lower === '添加记事...' || lower === '添加记事…'
                || lower === 'take a note' || lower === 'take a note...' || lower === 'take a note…'
                || lower === '标题' || lower === '標題' || lower === 'title';
        };

        let body = findNoteBody();
        if (body) {
            const curBodyText = getNoteText(body);
            const titleEl = findNoteTitle(body);
            const curTitleText = titleEl ? getNoteText(titleEl) : '';
            const hasBodyResidual = !isPlaceholderText(curBodyText) && (
                (lastSaved && curBodyText.includes(lastSaved)) || curBodyText.length > 0
            );
            const hasTitleResidual = !isPlaceholderText(curTitleText) && curTitleText.length > 0;
            const hasResidual = hasBodyResidual || hasTitleResidual;
            if (hasResidual && attempt < 6) {
                triggerClose(body, attempt >= 2);
                return 'CLOSING_RESIDUAL';
            }
            return 'READY';
        }

        // 只在初次和第 6 次尝试时点击 promptBox，避免每 40ms 重复点击干扰展开
        if (attempt === 0 || attempt === 6) {
            const promptBox = findPromptBox();
            if (!promptBox) return 'NO_PROMPT';
            try {
                promptBox.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, view: window }));
                promptBox.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, cancelable: true, view: window }));
            } catch (_) {}
            promptBox.click();
        }

        if (attempt >= 12) {
            const allEditable = Array.from(document.querySelectorAll('div[contenteditable="true"]'))
                .filter(el => !isInHeaderOrNav(el) && isFastDisplayed(el));
            if (allEditable.length > 0) return 'READY';
        }
        return 'EXPANDING';
        """

        webView.callAsyncJavaScript(
            js,
            arguments: ["attempt": attempt, "lastSaved": lastSavedText],
            in: nil,
            in: .page
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure(let error):
                    completion(.failure(.scriptExecutionFailed(error.localizedDescription)))
                case .success(let value):
                    let status = value as? String ?? ""
                    switch status {
                    case "READY":
                        completion(.success(()))
                    case "NO_PROMPT":
                        completion(.failure(.scriptExecutionFailed("未找到 Google Keep 记事输入框，请稍候重试")))
                    case "CLOSING_RESIDUAL", "EXPANDING":
                        if attempt >= 15 {
                            completion(.failure(.scriptExecutionFailed("记事输入框未能成功展开 (\(status))")))
                            return
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                            self?.prepareFreshComposer(attempt: attempt + 1, completion: completion)
                        }
                    default:
                        completion(.failure(.scriptExecutionFailed("记事输入框状态异常")))
                    }
                }
            }
        }
    }

    /// 阶段 2：向已就绪的空白记事框填入标题与正文；若含图片附件则触发上传并由 Swift GCD 轮询上传进度
    private func injectText(title: String, body: String, completion: @escaping (Result<Void, KeepError>) -> Void) {
        let injectJS = """
        \(Self.jsDomHelpers)
        const insertIntoEditable = (el, value) => {
            el.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, view: window }));
            el.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, cancelable: true, view: window }));
            el.click();
            el.focus();
            const isCE = el.isContentEditable || el.getAttribute('contenteditable') === 'true';
            if (!isCE) {
                // 策略 1：WebKit 安全策略会丢弃 ClipboardEvent 构造器中的 clipboardData，用 defineProperty 显式挂载 DataTransfer
                try {
                    const dt = new DataTransfer();
                    dt.setData('text/plain', value);
                    const pasteEvt = new Event('paste', { bubbles: true, cancelable: true });
                    Object.defineProperty(pasteEvt, 'clipboardData', { value: dt });
                    el.dispatchEvent(pasteEvt);
                } catch (_) {}
                if (getNoteText(el).length > 0) {
                    return getNoteText(el).length;
                }
                // 策略 2：WebKit 原生 TextEvent (textInput)
                try {
                    const textEvt = document.createEvent('TextEvent');
                    textEvt.initTextEvent('textInput', true, true, window, value, 0, '');
                    el.dispatchEvent(textEvt);
                } catch (_) {}
                if (getNoteText(el).length > 0) {
                    return getNoteText(el).length;
                }
                // 策略 3：beforeinput insertText
                try {
                    el.dispatchEvent(new InputEvent('beforeinput', {
                        bubbles: true,
                        cancelable: true,
                        inputType: 'insertText',
                        data: value
                    }));
                } catch (_) {}
                if (getNoteText(el).length > 0) {
                    return getNoteText(el).length;
                }
            }
            try {
                const range = document.createRange();
                range.selectNodeContents(el);
                range.collapse(false);
                const sel = window.getSelection();
                if (sel) {
                    sel.removeAllRanges();
                    sel.addRange(range);
                }
            } catch (_) {}
            const inserted = document.execCommand('insertText', false, value);
            if (!inserted || getNoteText(el).length === 0) {
                el.innerText = value;
            }
            try {
                el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: value }));
            } catch (_) {
                el.dispatchEvent(new Event('input', { bubbles: true }));
            }
            el.dispatchEvent(new Event('change', { bubbles: true }));
            return getNoteText(el).length;
        };

        let noteBody = findNoteBody();
        if (!noteBody) {
            const allEditable = Array.from(document.querySelectorAll('div[contenteditable="true"]'))
                .filter(el => !isInHeaderOrNav(el) && isFastDisplayed(el));
            if (allEditable.length > 0) {
                noteBody = allEditable[allEditable.length - 1];
            }
        }
        if (!noteBody) return { success: false, error: '记事输入框未能成功展开' };

        let bodyToWrite = body || '';
        let wroteTitleLen = 0;
        let wroteBodyLen = 0;

        let finalBody = bodyToWrite;
        if (title && title.length > 0) {
            const noteTitle = findNoteTitle(noteBody);
            if (noteTitle) {
                wroteTitleLen = insertIntoEditable(noteTitle, title);
            } else {
                // 极端降级保护：若未定位到标题框，则合并写入正文框确保不丢数据
                finalBody = finalBody.length > 0 ? (title + '\\n' + finalBody) : title;
            }
        }

        if (finalBody.length > 0) {
            // Google Keep 新版富文本正文区（.IZ65Hb-vIzZGf-L9AdLc-haAclf / role="combobox" / 内含 <p><br data-ri="0"></p>）
            // 即使 contenteditable="true"，直接 execCommand/innerText 也会绕过其内部富文本模型导致无标题笔记被判定为空而丢弃，
            // 必须统一走 Swift 原生 WKWebView paste: 派发 isTrusted 粘贴事件，才能正确写入内部文档模型并保留多行段落。
            const isRichTextBody = noteBody.classList.contains('IZ65Hb-vIzZGf-L9AdLc-haAclf')
                || noteBody.getAttribute('role') === 'combobox'
                || noteBody.querySelector('p [data-ri], p br[data-ri]') !== null;
            const bodyIsCE = !isRichTextBody && (noteBody.isContentEditable || noteBody.getAttribute('contenteditable') === 'true');
            if (bodyIsCE) {
                wroteBodyLen = insertIntoEditable(noteBody, finalBody);
            } else {
                noteBody.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, view: window }));
                noteBody.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, cancelable: true, view: window }));
                noteBody.click();
                noteBody.focus();
                try {
                    const targetNode = noteBody.querySelector('p') || noteBody;
                    const range = document.createRange();
                    range.selectNodeContents(targetNode);
                    range.collapse(false);
                    const sel = window.getSelection();
                    if (sel) {
                        sel.removeAllRanges();
                        sel.addRange(range);
                    }
                } catch (_) {}
                return {
                    success: true,
                    needsNativePaste: true,
                    pasteText: finalBody
                };
            }
        }

        return { success: true };
        """

        webView.callAsyncJavaScript(
            injectJS,
            arguments: ["title": title, "body": body],
            in: nil,
            in: .page
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let value):
                    guard let dict = value as? [String: Any], let ok = dict["success"] as? Bool, ok else {
                        let errMsg = (value as? [String: Any])?["error"] as? String ?? "保存响应格式异常"
                        completion(.failure(.scriptExecutionFailed(errMsg)))
                        return
                    }
                    let needsNativePaste = dict["needsNativePaste"] as? Bool ?? false

                    if needsNativePaste, let pasteText = dict["pasteText"] as? String {
                        self.performNativePasteIntoWebView(text: pasteText) {
                            completion(.success(()))
                        }
                        return
                    }
                    completion(.success(()))
                case .failure(let error):
                    completion(.failure(.scriptExecutionFailed(error.localizedDescription)))
                }
            }
        }
    }

    /// 通过 macOS 原生 WKWebView paste: 派发 isTrusted 粘贴事件给 Google Keep 新版富文本编辑器，并在完成后无损还原用户剪贴板
    private func performNativePasteIntoWebView(text: String, completion: @escaping () -> Void) {
        let pb = NSPasteboard.general
        // 1. 完整快照当前用户剪贴板的所有项与类型
        var savedItems: [[(NSPasteboard.PasteboardType, Data)]] = []
        if let items = pb.pasteboardItems {
            for item in items {
                var pairs: [(NSPasteboard.PasteboardType, Data)] = []
                for type in item.types {
                    if let data = item.data(forType: type) {
                        pairs.append((type, data))
                    }
                }
                if !pairs.isEmpty {
                    savedItems.append(pairs)
                }
            }
        }

        // 2. 写入待粘贴正文并触发 WKWebView 原生 paste:
        pb.clearContents()
        pb.setString(text, forType: .string)
        let myChangeCount = pb.changeCount

        backgroundWindow.makeFirstResponder(webView)
        NSApp.sendAction(#selector(NSText.paste(_:)), to: webView, from: nil)

        // 3. 等待 120ms 让 Google Keep 新版编辑器完整吸收粘贴内容，然后无损还原用户剪贴板
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            if pb.changeCount == myChangeCount {
                pb.clearContents()
                if !savedItems.isEmpty {
                    var restored: [NSPasteboardItem] = []
                    for pairs in savedItems {
                        let item = NSPasteboardItem()
                        for (type, data) in pairs {
                            item.setData(data, forType: type)
                        }
                        restored.append(item)
                    }
                    pb.writeObjects(restored)
                }
            }
            completion()
        }
    }

    // MARK: - 图片上传（点击 Keep「添加图片」→ runOpenPanel 注入；若未唤起文件面板则回退为直接向 input[type=file] 注入 File）

    /// 图片上传阶段共享的 JS 片段：定位当前记事卡片、统计卡片内图片
    private static let jsImageHelpers = """
    const findComposerCard = (noteBody) => {
        if (!noteBody) return null;
        const c = noteBody.closest('.IZ65Hb-s2gQvd');
        if (c) return c;
        let node = noteBody;
        for (let d = 0; d < 5 && node.parentElement && node.parentElement !== document.body; d++) node = node.parentElement;
        return node;
    };
    const countCardImages = (card) => {
        if (!card) return 0;
        let n = 0;
        for (const img of card.querySelectorAll('img')) {
            const src = img.getAttribute('src') || '';
            if (src.startsWith('blob:') || src.startsWith('data:') || src.startsWith('http')) n++;
        }
        return n;
    };
    const isAddImageButton = (b) => {
        const aria = (b.getAttribute('aria-label') || '').toLowerCase();
        const tooltip = (b.getAttribute('data-tooltip') || '').toLowerCase();
        const isAddImg = aria.includes('添加图片') || aria.includes('新增圖片') || aria.includes('add image')
            || tooltip.includes('添加图片') || tooltip.includes('新增圖片') || tooltip.includes('add image');
        const isNewNoteBtn = aria.includes('新建') || aria.includes('new note');
        return isAddImg && !isNewNoteBtn && !isInHeaderOrNav(b) && isFastDisplayed(b);
    };
    const findAddImageButton = (noteBody) => {
        let node = noteBody ? noteBody.parentElement : null;
        for (let d = 0; d < 12 && node && node !== document.body; d++) {
            for (const b of node.querySelectorAll('div[role="button"], button')) {
                if (isAddImageButton(b)) return b;
            }
            node = node.parentElement;
        }
        for (const b of document.querySelectorAll('div[role="button"], button')) {
            if (isAddImageButton(b)) return b;
        }
        return null;
    };
    const uploadSnapshot = () => {
        const body = findNoteBody();
        const card = findComposerCard(body);
        return {
            docImgs: document.querySelectorAll('img').length,
            cardImgs: countCardImages(card),
            hasProgress: document.querySelector('[role="progressbar"]') !== null
        };
    };
    """

    private struct UploadContext {
        let images: [NoteAttachment]
        let baseDocImgs: Int
        let baseCardImgs: Int
        let basePanelCount: Int
        let startTime: CFAbsoluteTime
        var fallbackTime: CFAbsoluteTime?
        var fallbackNote: String = ""
        var sawProgress = false
    }

    /// 上传全部图片；仅在确认 Keep 记事卡片中出现新图片且无进度条后才返回成功
    private func uploadImages(_ images: [NoteAttachment], completion: @escaping (Result<Void, KeepError>) -> Void) {
        let clickJS = """
        (function() {
            \(Self.jsDomHelpers)
            \(Self.jsImageHelpers)
            const snap = uploadSnapshot();
            const btn = findAddImageButton(findNoteBody());
            if (!btn) return { success: false, error: '未找到 Google Keep 添加图片按钮', docImgs: snap.docImgs, cardImgs: snap.cardImgs };
            // Keep 的按钮基于 Closure 控件，动作常在 mouseup 触发，仅 click() 可能被忽略，因此补齐完整指针序列
            const opts = { bubbles: true, cancelable: true, view: window, button: 0 };
            try { btn.dispatchEvent(new PointerEvent('pointerdown', opts)); } catch (_) {}
            try { btn.dispatchEvent(new MouseEvent('mousedown', opts)); } catch (_) {}
            try { btn.dispatchEvent(new PointerEvent('pointerup', opts)); } catch (_) {}
            try { btn.dispatchEvent(new MouseEvent('mouseup', opts)); } catch (_) {}
            btn.click();
            return { success: true, docImgs: snap.docImgs, cardImgs: snap.cardImgs };
        })();
        """
        let basePanelCount = openPanelInvocationCount
        webView.evaluateJavaScript(clickJS) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let dict = result as? [String: Any]
                let ctx = UploadContext(
                    images: images,
                    baseDocImgs: dict?["docImgs"] as? Int ?? 0,
                    baseCardImgs: dict?["cardImgs"] as? Int ?? 0,
                    basePanelCount: basePanelCount,
                    startTime: CFAbsoluteTimeGetCurrent()
                )
                if let error = error {
                    self.failUpload(ctx, reason: "点击添加图片失败：\(error.localizedDescription)", completion: completion)
                    return
                }
                if (dict?["success"] as? Bool) != true {
                    // 找不到按钮时直接尝试文件控件注入
                    var next = ctx
                    next.fallbackNote = dict?["error"] as? String ?? "未找到添加图片按钮"
                    self.injectFilesFallback(next, completion: completion)
                    return
                }
                self.pollImageUpload(ctx, completion: completion)
            }
        }
    }

    /// Swift GCD 轮询图片上传进度（每 100ms，不受后台 WebKit 定时器节流）
    private func pollImageUpload(_ ctx: UploadContext, completion: @escaping (Result<Void, KeepError>) -> Void) {
        let checkJS = """
        (function() {
            \(Self.jsDomHelpers)
            \(Self.jsImageHelpers)
            return uploadSnapshot();
        })();
        """
        webView.evaluateJavaScript(checkJS) { [weak self] result, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                var ctx = ctx
                let dict = result as? [String: Any]
                let docImgs = dict?["docImgs"] as? Int ?? ctx.baseDocImgs
                let cardImgs = dict?["cardImgs"] as? Int ?? ctx.baseCardImgs
                let hasProgress = dict?["hasProgress"] as? Bool ?? false
                if hasProgress { ctx.sawProgress = true }
                let added = max(docImgs - ctx.baseDocImgs, cardImgs - ctx.baseCardImgs)
                let expected = ctx.images.count

                if added >= expected && !hasProgress {
                    self.pendingUploadURLs.removeAll()
                    completion(.success(()))
                    return
                }

                let now = CFAbsoluteTimeGetCurrent()
                let elapsed = now - ctx.startTime
                let panelInvoked = self.openPanelInvocationCount > ctx.basePanelCount
                let noActivity = added == 0 && !ctx.sawProgress

                // 1. 点击 1.5s 后仍未唤起文件面板且毫无上传迹象：回退为直接注入文件控件
                if ctx.fallbackTime == nil && !panelInvoked && noActivity && elapsed >= 1.5 {
                    ctx.fallbackNote = "点击后未唤起文件选择"
                    self.injectFilesFallback(ctx, completion: completion)
                    return
                }
                // 2. 回退注入 5s 后仍毫无上传迹象：快速失败，不再让用户干等
                if let fb = ctx.fallbackTime, noActivity, !panelInvoked, now - fb >= 5.0 {
                    self.failUpload(ctx, reason: "Keep 未接收图片", completion: completion)
                    return
                }
                // 3. 已开始上传但总耗时超过 30s：部分完成算成功，否则超时失败
                if elapsed >= 30.0 {
                    if added > 0 {
                        self.pendingUploadURLs.removeAll()
                        completion(.success(()))
                    } else {
                        self.failUpload(ctx, reason: "图片上传超时", completion: completion)
                    }
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    self?.pollImageUpload(ctx, completion: completion)
                }
            }
        }
    }

    /// 回退方案：用 DataTransfer 构造 File 直接赋值给 Keep 页面中的 input[type=file] 并派发 change 事件
    private func injectFilesFallback(_ ctx: UploadContext, completion: @escaping (Result<Void, KeepError>) -> Void) {
        // 防止文件面板稍后才被唤起导致重复上传
        pendingUploadURLs.removeAll()
        let files: [[String: String]] = ctx.images.map {
            ["name": $0.filename, "mime": $0.mimeType, "b64": $0.data.base64EncodedString()]
        }
        let js = """
        const inputs = Array.from(document.querySelectorAll('input[type="file"]'));
        if (inputs.length === 0) return { success: false, error: '页面中没有文件上传控件' };
        const input = inputs.find(i => (i.getAttribute('accept') || '').includes('image')) || inputs[inputs.length - 1];
        const dt = new DataTransfer();
        for (const f of files) {
            const bin = atob(f.b64);
            const arr = new Uint8Array(bin.length);
            for (let i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
            dt.items.add(new File([arr], f.name, { type: f.mime }));
        }
        input.files = dt.files;
        input.dispatchEvent(new Event('input', { bubbles: true }));
        input.dispatchEvent(new Event('change', { bubbles: true }));
        return { success: true, inputs: inputs.length };
        """
        webView.callAsyncJavaScript(js, arguments: ["files": files], in: nil, in: .page) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                var next = ctx
                next.fallbackTime = CFAbsoluteTimeGetCurrent()
                switch result {
                case .success(let value):
                    let dict = value as? [String: Any]
                    if (dict?["success"] as? Bool) != true {
                        let err = dict?["error"] as? String ?? "未知错误"
                        self.failUpload(next, reason: "\(ctx.fallbackNote)，\(err)", completion: completion)
                        return
                    }
                    NSLog("[WebKitKeepService] 已回退为直接注入文件控件（%@）", ctx.fallbackNote)
                    self.pollImageUpload(next, completion: completion)
                case .failure(let error):
                    self.failUpload(next, reason: "\(ctx.fallbackNote)，注入失败：\(error.localizedDescription)", completion: completion)
                }
            }
        }
    }

    /// 上传失败：采集页面诊断信息写入 ~/Library/Logs/KeepCapture/image_upload.log 后返回失败
    private func failUpload(_ ctx: UploadContext, reason: String, completion: @escaping (Result<Void, KeepError>) -> Void) {
        pendingUploadURLs.removeAll()
        let diagJS = """
        (function() {
            \(Self.jsDomHelpers)
            \(Self.jsImageHelpers)
            const body = findNoteBody();
            const card = findComposerCard(body);
            const labels = [];
            if (card) {
                for (const b of card.querySelectorAll('div[role="button"], button')) {
                    const l = b.getAttribute('aria-label') || b.getAttribute('data-tooltip') || '';
                    if (l) labels.push(l);
                    if (labels.length >= 40) break;
                }
            }
            const inputs = Array.from(document.querySelectorAll('input[type="file"]')).map(i => i.getAttribute('accept') || '*');
            return JSON.stringify({ hasBody: !!body, hasCard: !!card, snap: uploadSnapshot(), fileInputs: inputs, cardButtons: labels });
        })();
        """
        webView.evaluateJavaScript(diagJS) { [weak self] result, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let info = """
                [\(Date())] 图片上传失败：\(reason)
                  images=\(ctx.images.count) panelInvoked=\(self.openPanelInvocationCount - ctx.basePanelCount) fallback=\(ctx.fallbackTime != nil) sawProgress=\(ctx.sawProgress) base(doc=\(ctx.baseDocImgs), card=\(ctx.baseCardImgs))
                  dom=\(result as? String ?? "n/a")

                """
                NSLog("[WebKitKeepService] %@", info)
                Self.appendUploadLog(info)
                completion(.failure(.scriptExecutionFailed(reason)))
            }
        }
    }

    private static func appendUploadLog(_ text: String) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/KeepCapture", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("image_upload.log")
        guard let data = text.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    /// 阶段 3：精准点击当前记事卡片的“关闭”按钮提交
    private func clickCloseComposer(completion: @escaping (Result<Void, KeepError>) -> Void) {
        let closeJS = """
        (function() {
            \(Self.jsDomHelpers)
            const body = findNoteBody();
            triggerClose(body, false);
            return true;
        })();
        """
        webView.evaluateJavaScript(closeJS) { _, error in
            DispatchQueue.main.async {
                if let error = error {
                    completion(.failure(.scriptExecutionFailed(error.localizedDescription)))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    /// 端到端自测入口（供 --self-test 命令行验证真实 Keep 页面：多行拆标题+正文，并严格核验 DOM 落位）
    func runSelfTest(completion: @escaping (Bool, String) -> Void) {
        ensureReady(timeout: 12.0) { [weak self] state in
            guard let self = self else { return }
            guard state == .loggedIn else {
                completion(false, "Keep 未登录或连接超时: \(state)")
                return
            }
            let tag = "自测_\(Int(Date().timeIntervalSince1970) % 10000)"
            let testTitle = "标题_\(tag)"
            let testBody = "正文第一行_\(tag)\n正文第二行"
            let fullText = "\(testTitle)\n\(testBody)"

            self.saveNote(text: fullText, images: []) { result in
                switch result {
                case .failure(let err):
                    completion(false, "多行 saveNote 失败: \(err.localizedDescription)")
                case .success:
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        let verifyJS = """
                        (function() {
                            const cards = Array.from(document.querySelectorAll('.IZ65Hb-n0tgWb, .IZ65Hb-TBnied, [role="listitem"]'));
                            const tStr = \(Self.jsStringLiteral(testTitle));
                            const bStr = \(Self.jsStringLiteral("正文第一行_" + tag));
                            let matchedCard = null;
                            for (const c of cards) {
                                const txt = c.innerText || '';
                                if (txt.includes(tStr) && txt.includes(bStr)) {
                                    const titleEl = c.querySelector('.r4nke-YPqjbf, .IZ65Hb-r4nke-haAclf');
                                    const bodyEl = c.querySelector('.h1U9Be-YPqjbf, .IZ65Hb-qJTHM-haAclf');
                                    matchedCard = {
                                        titleText: titleEl ? titleEl.innerText.trim() : '',
                                        bodyText: bodyEl ? bodyEl.innerText.trim() : '',
                                        fullText: txt.trim().slice(0, 80)
                                    };
                                    break;
                                }
                            }
                            const allText = document.body ? document.body.innerText : '';
                            return JSON.stringify({
                                hasTitleInPage: allText.includes(tStr),
                                hasBodyInPage: allText.includes(bStr),
                                matchedCard: matchedCard
                            });
                        })();
                        """
                        self.webView.evaluateJavaScript(verifyJS) { res, err in
                            let info = (res as? String) ?? (err?.localizedDescription ?? "nil")
                            let ok = info.contains("\"hasTitleInPage\":true") && info.contains("\"hasBodyInPage\":true")
                            completion(ok, "多行验证(\(tag)): \(info)")
                        }
                    }
                }
            }
        }
    }

    private static func jsStringLiteral(_ s: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [s]),
           let arrStr = String(data: data, encoding: .utf8),
           arrStr.count >= 2 {
            return String(arrStr.dropFirst().dropLast())
        }
        return "\"\""
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}
