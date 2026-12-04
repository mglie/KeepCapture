import AppKit
import WebKit

/// 支持拦截剪贴板图片粘贴（⌘V）的原生多行文本框
private final class CaptureTextView: NSTextView {
    var onImagePasted: ((NSImage, NoteAttachment) -> Void)?

    private static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "bmp", "tiff", "tif"
    ]

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general

        // 1. 检查剪贴板中的图片文件 URL（访达 ⌘C 复制文件等）
        var candidateURLs: [URL] = []
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            candidateURLs.append(contentsOf: urls)
        }
        if candidateURLs.isEmpty, let filePaths = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            candidateURLs.append(contentsOf: filePaths.map { URL(fileURLWithPath: $0) })
        }
        if candidateURLs.isEmpty, let urlStr = pb.string(forType: .fileURL), let url = URL(string: urlStr) {
            candidateURLs.append(url)
        }

        if !candidateURLs.isEmpty {
            var handledAnyImage = false
            for url in candidateURLs {
                let ext = url.pathExtension.lowercased()
                guard Self.supportedImageExtensions.contains(ext),
                      let image = NSImage(contentsOf: url) else { continue }

                if let attachment = Self.makeAttachment(from: image, fileURL: url) {
                    onImagePasted?(image, attachment)
                    handledAnyImage = true
                }
            }
            if handledAnyImage {
                return
            }
        }

        // 2. 直接读取剪贴板中的原始图片二进制（系统截图 ⌘⇧⌃4、微信/QQ 截图、浏览器复制图片等）
        let directImageTypes: [(NSPasteboard.PasteboardType, String, String)] = [
            (.png, "png", "image/png"),
            (NSPasteboard.PasteboardType("public.jpeg"), "jpg", "image/jpeg"),
            (NSPasteboard.PasteboardType("com.compuserve.gif"), "gif", "image/gif"),
            (NSPasteboard.PasteboardType("org.webmproject.webp"), "webp", "image/webp")
        ]
        for (pbType, ext, mime) in directImageTypes {
            if let rawData = pb.data(forType: pbType), !rawData.isEmpty, let image = NSImage(data: rawData) {
                let timestamp = Int(Date().timeIntervalSince1970)
                let attachment = NoteAttachment(data: rawData, filename: "pasted_\(timestamp).\(ext)", mimeType: mime)
                onImagePasted?(image, attachment)
                return
            }
        }

        // 3. 兼容 TIFF / 其他 macOS 图像表示形式
        if let tiffData = pb.data(forType: .tiff), let image = NSImage(data: tiffData),
           let attachment = Self.makeAttachment(from: image, fileURL: nil) {
            onImagePasted?(image, attachment)
            return
        }

        if let image = NSImage(pasteboard: pb),
           let attachment = Self.makeAttachment(from: image, fileURL: nil) {
            onImagePasted?(image, attachment)
            return
        }

        // 4. 普通文本，强制以纯文本粘贴，避免外部富文本格式污染动态标题/正文排版
        pasteAsPlainText(sender)
    }

    private static func makeAttachment(from image: NSImage, fileURL: URL?) -> NoteAttachment? {
        // 如果是本地 JPEG/PNG/GIF/WebP 文件，直接保留原始文件字节（避免无谓重编码放大体积）
        if let url = fileURL {
            let ext = url.pathExtension.lowercased()
            if ["png", "jpg", "jpeg", "gif", "webp"].contains(ext),
               let rawData = try? Data(contentsOf: url), !rawData.isEmpty {
                let mime: String
                switch ext {
                case "jpg", "jpeg": mime = "image/jpeg"
                case "gif": mime = "image/gif"
                case "webp": mime = "image/webp"
                default: mime = "image/png"
                }
                return NoteAttachment(data: rawData, filename: url.lastPathComponent, mimeType: mime)
            }
        }

        // 截图、TIFF 或 HEIC 统一转换为标准 PNG
        guard let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            return nil
        }

        let timestamp = Int(Date().timeIntervalSince1970)
        return NoteAttachment(data: pngData, filename: "pasted_\(timestamp).png", mimeType: "image/png")
    }
}

/// 粘贴图片的缩略图预览卡片（带右上角删除按钮）
private final class ThumbnailItemView: NSView {
    let attachmentID: UUID
    var onRemove: ((UUID) -> Void)?

    init(image: NSImage, attachmentID: UUID) {
        self.attachmentID = attachmentID
        super.init(frame: NSRect(x: 0, y: 0, width: 56, height: 56))
        self.translatesAutoresizingMaskIntoConstraints = false
        self.wantsLayer = true

        let imageView = NSImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 6
        imageView.layer?.masksToBounds = true
        imageView.layer?.borderWidth = 0.5
        imageView.layer?.borderColor = NSColor.black.withAlphaComponent(0.15).cgColor
        addSubview(imageView)

        let closeBtn = NSButton(title: "×", target: self, action: #selector(handleRemove))
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.isBordered = false
        closeBtn.wantsLayer = true
        closeBtn.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        closeBtn.layer?.cornerRadius = 8
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        closeBtn.attributedTitle = NSAttributedString(
            string: "×",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                .foregroundColor: NSColor.white,
                .paragraphStyle: paragraph
            ]
        )
        addSubview(closeBtn)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 56),
            heightAnchor.constraint(equalToConstant: 56),

            imageView.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),

            closeBtn.topAnchor.constraint(equalTo: topAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: trailingAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 16),
            closeBtn.heightAnchor.constraint(equalToConstant: 16)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleRemove() {
        onRemove?(attachmentID)
    }
}

/// 自定义圆角扁平按钮，支持主题配色、描边、悬停与禁用态反馈
private final class StyledActionButton: NSButton {
    var normalBackgroundColor: NSColor = .clear { didSet { updateStyle() } }
    var hoverBackgroundColor: NSColor = .clear { didSet { updateStyle() } }
    var borderColor: NSColor? = nil { didSet { updateStyle() } }
    var textColor: NSColor = .labelColor { didSet { updateStyle() } }
    var buttonFont: NSFont = NSFont.systemFont(ofSize: 13.5, weight: .regular) { didSet { updateStyle() } }

    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override var title: String {
        didSet { updateStyle() }
    }

    override var isEnabled: Bool {
        didSet { updateStyle() }
    }

    init(title: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        self.isBordered = false
        self.wantsLayer = true
        self.layer?.cornerRadius = 8
        self.layer?.masksToBounds = true
        self.setButtonType(.momentaryChange)
        updateStyle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        updateStyle()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        updateStyle()
    }

    func updateStyle() {
        let bg = (isHovered && isEnabled) ? hoverBackgroundColor : normalBackgroundColor
        layer?.backgroundColor = bg.cgColor
        if let border = borderColor {
            layer?.borderWidth = 1.0
            layer?.borderColor = border.cgColor
        } else {
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }
        alphaValue = isEnabled ? 1.0 : 0.55

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: buttonFont,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph
        ]
        self.attributedTitle = NSAttributedString(string: title, attributes: attrs)
    }
}

/// 左下角悬停浮现的“打开 Google Keep”精致胶囊按钮容器
private final class OpenKeepHoverZoneView: NSView {
    let pillButton = NSButton()
    var isEnabledForReveal: Bool = true {
        didSet {
            isHidden = !isEnabledForReveal
            if !isEnabledForReveal {
                isZoneHovered = false
                pillButton.alphaValue = 0
            }
        }
    }
    var shouldSuppressReveal: (() -> Bool)?
    var onClicked: (() -> Void)?

    private var normalBg: NSColor = .clear
    private var hoverBg: NSColor = .clear
    private var borderColor: NSColor = .clear
    private var contentColor: NSColor = .labelColor

    private var isZoneHovered = false
    private var isButtonHovered = false
    private var zoneTrackingArea: NSTrackingArea?
    private var buttonTrackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.translatesAutoresizingMaskIntoConstraints = false
        self.wantsLayer = true

        pillButton.translatesAutoresizingMaskIntoConstraints = false
        pillButton.isBordered = false
        pillButton.wantsLayer = true
        pillButton.layer?.backgroundColor = NSColor.clear.cgColor
        pillButton.layer?.borderWidth = 0
        pillButton.alphaValue = 0.0
        pillButton.title = ""
        pillButton.imagePosition = .imageOnly
        pillButton.imageScaling = .scaleProportionallyDown
        if let iconURL = Bundle.main.url(forResource: "keep_bulb", withExtension: "png"),
           let bulbImage = NSImage(contentsOf: iconURL) {
            bulbImage.size = NSSize(width: 26, height: 26)
            pillButton.image = bulbImage
        } else if let icon = NSImage(systemSymbolName: "lightbulb.fill", accessibilityDescription: "在浏览器中打开 Google Keep") {
            let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            let styledIcon = icon.withSymbolConfiguration(config)
            styledIcon?.isTemplate = true
            pillButton.image = styledIcon
        }
        pillButton.toolTip = "在浏览器中打开 Google Keep"
        pillButton.target = self
        pillButton.action = #selector(handleButtonClick)
        addSubview(pillButton)

        NSLayoutConstraint.activate([
            pillButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            pillButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            pillButton.widthAnchor.constraint(equalToConstant: 32),
            pillButton.heightAnchor.constraint(equalToConstant: 32)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: AppTheme) {
        self.normalBg = theme.cancelButtonBackgroundColor.withAlphaComponent(0.78)
        self.hoverBg = theme.cancelButtonHoverBackgroundColor
        self.borderColor = theme.cancelButtonBorderColor.withAlphaComponent(0.85)
        switch theme {
        case .dark:
            self.contentColor = NSColor(srgbRed: 0.957, green: 0.769, blue: 0.188, alpha: 1.0) // #F4C430
        case .light, .keepYellow:
            self.contentColor = NSColor(srgbRed: 0.910, green: 0.639, blue: 0.090, alpha: 1.0) // #E8A317
        }
        refreshButtonVisuals()
    }

    func resetHiddenState() {
        isZoneHovered = false
        isButtonHovered = false
        pillButton.alphaValue = 0.0
    }

    private func refreshButtonVisuals() {
        pillButton.layer?.backgroundColor = NSColor.clear.cgColor
        pillButton.layer?.borderWidth = 0
        pillButton.layer?.borderColor = nil
        if isZoneHovered {
            pillButton.alphaValue = isButtonHovered ? 1.0 : 0.85
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = zoneTrackingArea { removeTrackingArea(existing) }
        zoneTrackingArea = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: ["zone": "container"]
        )
        addTrackingArea(zoneTrackingArea!)

        if let existingBtn = buttonTrackingArea { pillButton.removeTrackingArea(existingBtn) }
        buttonTrackingArea = NSTrackingArea(
            rect: pillButton.bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: ["zone": "button"]
        )
        pillButton.addTrackingArea(buttonTrackingArea!)
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabledForReveal else { return }
        if let zone = event.trackingArea?.userInfo?["zone"] as? String, zone == "button" {
            isButtonHovered = true
            refreshButtonVisuals()
            NSCursor.pointingHand.set()
            return
        }
        guard shouldSuppressReveal?() != true else { return }
        isZoneHovered = true
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            pillButton.animator().alphaValue = 1.0
        }
    }

    override func mouseExited(with event: NSEvent) {
        if let zone = event.trackingArea?.userInfo?["zone"] as? String, zone == "button" {
            isButtonHovered = false
            refreshButtonVisuals()
            NSCursor.arrow.set()
            return
        }
        isZoneHovered = false
        isButtonHovered = false
        refreshButtonVisuals()
        NSCursor.arrow.set()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            pillButton.animator().alphaValue = 0.0
        }
    }

    @objc private func handleButtonClick() {
        guard pillButton.alphaValue > 0.1 else { return }
        resetHiddenState()
        onClicked?()
    }
}

final class CaptureViewController: NSViewController, NSTextViewDelegate, CaptureKeyHandlerDelegate, WKNavigationDelegate {
    
    // MARK: - UI 元素
    private let scrollView = NSScrollView()
    private let textView = CaptureTextView()

    // 粘贴图片预览条（无图片时高度自动收起为 0，保持默认极简外观）
    private let attachmentScrollView = NSScrollView()
    private let attachmentStackView = NSStackView()
    private var attachmentHeightConstraint: NSLayoutConstraint!
    private var attachmentTopSpacingConstraint: NSLayoutConstraint!
    
    private let openKeepHoverZone = OpenKeepHoverZoneView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let cancelButton = StyledActionButton(title: "取消", target: nil, action: nil)
    private let saveButton = StyledActionButton(title: "保存", target: nil, action: nil)

    // 原位展开登录容器（按需懒加载，平时零内存占用）
    private var inlineLoginContainer: NSView?
    private var inlineLoginWebView: WKWebView?
    private var inlineLoginStatusLabel: NSTextField?
    private var frameBeforeInlineLogin: NSRect?
    private(set) var isShowingInlineLogin = false
    
    // MARK: - 依赖与状态
    var keepService: KeepServiceProtocol = WebKitKeepService.shared
    var onDismissRequested: (() -> Void)?
    var onOpenSettingsRequested: (() -> Void)?
    
    private var attachedImages: [(image: NSImage, attachment: NoteAttachment)] = []
    private var isSaving = false
    private var currentTextColor: NSColor = SettingsManager.shared.currentTheme.textColor

    private let bodyFont = NSFont.systemFont(ofSize: 15, weight: .regular)
    private let titleFont = NSFont.systemFont(ofSize: 17, weight: .semibold)
    private lazy var titleParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 4
        return style
    }()
    private lazy var bodyParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 0
        return style
    }()

    // MARK: - 生命周期
    override func loadView() {
        let initialSize = SettingsManager.shared.panelSize
        let root = NSView(frame: NSRect(origin: .zero, size: initialSize))
        root.wantsLayer = true
        self.view = root
        setupUI()
        applyTheme(SettingsManager.shared.currentTheme)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleThemeChanged(_:)),
            name: SettingsManager.themeChangedNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOpenKeepButtonVisibilityChanged),
            name: SettingsManager.openKeepButtonVisibilityChangedNotification,
            object: nil
        )
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        applyTheme(SettingsManager.shared.currentTheme)
        openKeepHoverZone.resetHiddenState()
        updateOpenKeepButtonVisibility()
        focusInput()
    }

    // MARK: - UI 布局与配置
    private func setupUI() {
        // 1. 文本输入框与滚动视图配置
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = NSFont.systemFont(ofSize: 15, weight: .regular)
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.delegate = self
        textView.onImagePasted = { [weak self] image, attachment in
            self?.addAttachedImage(image: image, attachment: attachment)
        }
        
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: 448, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        
        scrollView.documentView = textView
        view.addSubview(scrollView)

        // 2. 图片缩略图横向预览条（默认收起）
        attachmentScrollView.translatesAutoresizingMaskIntoConstraints = false
        attachmentScrollView.hasHorizontalScroller = false
        attachmentScrollView.hasVerticalScroller = false
        attachmentScrollView.borderType = .noBorder
        attachmentScrollView.drawsBackground = false
        attachmentScrollView.isHidden = true

        attachmentStackView.translatesAutoresizingMaskIntoConstraints = false
        attachmentStackView.orientation = .horizontal
        attachmentStackView.alignment = .centerY
        attachmentStackView.spacing = 8
        attachmentScrollView.documentView = attachmentStackView
        NSLayoutConstraint.activate([
            attachmentStackView.leadingAnchor.constraint(equalTo: attachmentScrollView.contentView.leadingAnchor),
            attachmentStackView.topAnchor.constraint(equalTo: attachmentScrollView.contentView.topAnchor),
            attachmentStackView.bottomAnchor.constraint(equalTo: attachmentScrollView.contentView.bottomAnchor)
        ])
        view.addSubview(attachmentScrollView)

        // 3. 左下角悬停显示“打开 Google Keep”按钮区（默认隐藏，鼠标移入左下角平滑浮现）
        openKeepHoverZone.shouldSuppressReveal = { [weak self] in
            guard let self = self else { return false }
            return !self.statusLabel.stringValue.isEmpty
        }
        openKeepHoverZone.onClicked = { [weak self] in
            self?.openKeepInBrowserAction()
        }
        view.addSubview(openKeepHoverZone)

        // 4. 状态与错误提示标签
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.textColor = .systemRed
        statusLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isEditable = false
        statusLabel.isSelectable = false
        statusLabel.stringValue = ""
        view.addSubview(statusLabel)

        // 5. 取消按钮
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.buttonFont = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        view.addSubview(cancelButton)

        // 6. 保存按钮
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.buttonFont = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        saveButton.target = self
        saveButton.action = #selector(saveAction)
        saveButton.keyEquivalent = "\r"
        saveButton.keyEquivalentModifierMask = [.command]
        view.addSubview(saveButton)

        attachmentHeightConstraint = attachmentScrollView.heightAnchor.constraint(equalToConstant: 0)
        attachmentTopSpacingConstraint = attachmentScrollView.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 0)

        // 7. 约束布局
        NSLayoutConstraint.activate([
            // 输入区域
            scrollView.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            // 附件缩略图条
            attachmentTopSpacingConstraint,
            attachmentScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            attachmentScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            attachmentHeightConstraint,
            attachmentScrollView.bottomAnchor.constraint(equalTo: saveButton.topAnchor, constant: -12),

            // 左下角悬停热区（宽 100pt、高 44pt，与右侧「取消/保存」按钮垂直中线严格对齐）
            openKeepHoverZone.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            openKeepHoverZone.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
            openKeepHoverZone.widthAnchor.constraint(equalToConstant: 100),
            openKeepHoverZone.heightAnchor.constraint(equalToConstant: 44),

            // 底部操作栏
            saveButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            saveButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
            saveButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 78),
            saveButton.heightAnchor.constraint(equalToConstant: 32),

            cancelButton.trailingAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -10),
            cancelButton.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 78),
            cancelButton.heightAnchor.constraint(equalToConstant: 32),

            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: cancelButton.leadingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor)
        ])

        updateOpenKeepButtonVisibility()
    }

    // MARK: - 图片附件管理
    private func addAttachedImage(image: NSImage, attachment: NoteAttachment) {
        guard !isSaving else { return }
        attachedImages.append((image: image, attachment: attachment))
        if !statusLabel.stringValue.isEmpty {
            statusLabel.stringValue = ""
        }
        rebuildAttachmentThumbnails()
    }

    private func removeAttachedImage(id: UUID) {
        guard !isSaving else { return }
        attachedImages.removeAll { $0.attachment.id == id }
        rebuildAttachmentThumbnails()
    }

    private func rebuildAttachmentThumbnails() {
        for arranged in attachmentStackView.arrangedSubviews {
            attachmentStackView.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }

        for item in attachedImages {
            let thumb = ThumbnailItemView(image: item.image, attachmentID: item.attachment.id)
            thumb.onRemove = { [weak self] id in
                self?.removeAttachedImage(id: id)
            }
            attachmentStackView.addArrangedSubview(thumb)
        }

        let hasImages = !attachedImages.isEmpty
        attachmentScrollView.isHidden = !hasImages
        attachmentHeightConstraint.constant = hasImages ? 60 : 0
        attachmentTopSpacingConstraint.constant = hasImages ? 8 : 0
        view.layoutSubtreeIfNeeded()
    }

    // MARK: - 主题动态适配
    @objc private func handleThemeChanged(_ notification: Notification) {
        if let theme = notification.object as? AppTheme {
            applyTheme(theme)
        }
    }

    func applyTheme(_ theme: AppTheme) {
        currentTextColor = theme.textColor
        view.layer?.backgroundColor = theme.backgroundColor.cgColor
        textView.textColor = theme.textColor
        textView.insertionPointColor = theme.textColor
        view.appearance = theme.appearance
        updateDynamicTitleStyling()

        cancelButton.normalBackgroundColor = theme.cancelButtonBackgroundColor
        cancelButton.hoverBackgroundColor = theme.cancelButtonHoverBackgroundColor
        cancelButton.borderColor = theme.cancelButtonBorderColor
        cancelButton.textColor = theme.cancelButtonTextColor

        saveButton.normalBackgroundColor = theme.saveButtonBackgroundColor
        saveButton.hoverBackgroundColor = theme.saveButtonHoverBackgroundColor
        saveButton.borderColor = nil
        saveButton.textColor = theme.saveButtonTextColor

        openKeepHoverZone.applyTheme(theme)

        if let panel = view.window as? CapturePanel {
            panel.applyTheme(theme)
        }
    }

    @objc private func handleOpenKeepButtonVisibilityChanged() {
        updateOpenKeepButtonVisibility()
    }

    private func updateOpenKeepButtonVisibility() {
        openKeepHoverZone.isEnabledForReveal = SettingsManager.shared.showOpenKeepButton
    }

    @objc private func openKeepInBrowserAction() {
        if let url = URL(string: "https://keep.google.com") {
            NSWorkspace.shared.open(url)
        }
        onDismissRequested?()
    }

    // MARK: - 交互操作
    func focusInput() {
        view.window?.makeFirstResponder(textView)
    }

    func resetInput() {
        textView.string = ""
        attachedImages.removeAll()
        rebuildAttachmentThumbnails()
        statusLabel.stringValue = ""
        setSavingState(false)
        updateDynamicTitleStyling()
    }

    private func setSavingState(_ saving: Bool) {
        self.isSaving = saving
        saveButton.isEnabled = !saving
        cancelButton.isEnabled = !saving
        if saving {
            saveButton.title = attachedImages.isEmpty ? "保存中..." : "上传中..."
        } else {
            saveButton.title = "保存"
        }
        textView.isEditable = !saving
    }

    // MARK: - 按钮动作与快捷键响应
    @objc func saveAction() {
        guard !isSaving else { return }

        let content = textView.string
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && attachedImages.isEmpty {
            statusLabel.textColor = .systemRed
            statusLabel.stringValue = "内容不能为空"
            shakeWindow()
            return
        }

        statusLabel.stringValue = ""
        setSavingState(true)

        let attachments = attachedImages.map { $0.attachment }
        keepService.saveNote(text: content, images: attachments) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success:
                    self.setSavingState(false)
                    self.resetInput()
                    self.onDismissRequested?()
                case .failure(let error):
                    self.setSavingState(false)
                    self.statusLabel.textColor = .systemRed
                    if case .notLoggedIn = error {
                        self.statusLabel.stringValue = ""
                        self.presentInlineLogin()
                    } else if case .textSavedImageFailed = error {
                        // 文字已提交到 Keep：清空文字防止重复提交，仅保留图片供用户重试
                        self.textView.string = ""
                        self.updateDynamicTitleStyling()
                        self.statusLabel.stringValue = error.localizedDescription
                        self.focusInput()
                    } else {
                        self.statusLabel.stringValue = error.localizedDescription
                        self.shakeWindow()
                        self.focusInput()
                    }
                }
            }
        }
    }

    // MARK: - 原位展开登录（不另弹独立窗口，保留当前草稿）
    func presentInlineLogin() {
        guard !isShowingInlineLogin, let window = view.window else { return }
        isShowingInlineLogin = true
        frameBeforeInlineLogin = window.frame

        // 计算平滑展开后的目标尺寸，并限制在当前屏幕可见范围内
        let currentFrame = window.frame
        let targetW = max(currentFrame.width, 440)
        let targetH: CGFloat = 580
        var targetX = currentFrame.midX - targetW / 2
        var targetY = currentFrame.maxY - targetH
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            targetX = min(max(targetX, visible.minX + 12), visible.maxX - targetW - 12)
            targetY = min(max(targetY, visible.minY + 12), visible.maxY - targetH - 12)
        }
        let targetFrame = NSRect(x: targetX, y: targetY, width: targetW, height: targetH)

        // 构建原位登录视图覆盖层
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.wantsLayer = true
        container.layer?.backgroundColor = SettingsManager.shared.currentTheme.backgroundColor.cgColor

        let headerLabel = NSTextField(labelWithString: "请登录 Google 账号，完成后自动返回")
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        headerLabel.textColor = SettingsManager.shared.currentTheme.textColor
        container.addSubview(headerLabel)
        self.inlineLoginStatusLabel = headerLabel

        let backBtn = NSButton(title: "返回", target: self, action: #selector(dismissInlineLoginAction))
        backBtn.translatesAutoresizingMaskIntoConstraints = false
        backBtn.bezelStyle = .rounded
        backBtn.controlSize = .small
        container.addSubview(backBtn)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.customUserAgent = WebKitKeepService.desktopUserAgent
        webView.navigationDelegate = self
        container.addSubview(webView)

        view.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: view.topAnchor),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            headerLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            headerLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: backBtn.leadingAnchor, constant: -10),

            backBtn.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            backBtn.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),

            webView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 10),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        self.inlineLoginContainer = container
        self.inlineLoginWebView = webView

        if let url = URL(string: "https://accounts.google.com/ServiceLogin?continue=https://keep.google.com") {
            webView.load(URLRequest(url: url))
        }

        window.setFrame(targetFrame, display: true, animate: true)
    }

    @objc private func dismissInlineLoginAction() {
        dismissInlineLogin(restoreFocus: true)
    }

    func dismissInlineLogin(restoreFocus: Bool) {
        guard isShowingInlineLogin else { return }
        inlineLoginWebView?.navigationDelegate = nil
        inlineLoginWebView?.stopLoading()
        inlineLoginContainer?.removeFromSuperview()
        inlineLoginContainer = nil
        inlineLoginWebView = nil
        inlineLoginStatusLabel = nil

        if let savedFrame = frameBeforeInlineLogin, let window = view.window {
            window.setFrame(savedFrame, display: true, animate: true)
        }
        frameBeforeInlineLogin = nil
        isShowingInlineLogin = false

        if restoreFocus {
            focusInput()
        }
    }

    // MARK: - WKNavigationDelegate（原位登录完成自动收起）
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isShowingInlineLogin, webView === inlineLoginWebView else { return }
        let currentUrl = webView.url?.absoluteString ?? ""
        if currentUrl.contains("keep.google.com") && !currentUrl.contains("accounts.google.com") {
            inlineLoginStatusLabel?.textColor = .systemGreen
            inlineLoginStatusLabel?.stringValue = "✓ 登录成功，正在返回..."
            WebKitKeepService.shared.loginState = .loggedIn
            WebKitKeepService.shared.reload()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.dismissInlineLogin(restoreFocus: true)
            }
        }
    }

    @objc func cancelAction() {
        if isShowingInlineLogin {
            // 原位登录状态下按 Esc 仅退出登录视图，保留用户草稿
            dismissInlineLogin(restoreFocus: true)
            return
        }
        guard !isSaving else { return }
        resetInput()
        onDismissRequested?()
    }

    // MARK: - CaptureKeyHandlerDelegate 快捷键响应
    func handleSaveShortcut() {
        guard !isShowingInlineLogin else { return }
        saveAction()
    }

    func handleCancelShortcut() {
        cancelAction()
    }

    func handleOpenSettings() {
        onOpenSettingsRequested?()
    }

    // MARK: - NSTextViewDelegate
    func textDidChange(_ notification: Notification) {
        if !statusLabel.stringValue.isEmpty {
            statusLabel.stringValue = ""
        }
        updateDynamicTitleStyling()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        syncTypingAttributes()
    }

    /// 动态首行标题预览：严格与 NoteContentParser 保持一致
    /// 无换行或首行留空时保持普通正文字号；首行非空且回车换行后，首行即刻渲染为加粗标题样式；删回首行后恢复正文样式
    private func updateDynamicTitleStyling() {
        // 输入法组合态（如中文拼音未上屏）期间严禁修改 textStorage，避免打断候选词或光标跳动
        guard !textView.hasMarkedText() else { return }
        guard let textStorage = textView.textStorage else { return }

        let rawText = textView.string
        let fullLength = (rawText as NSString).length
        let parsed = NoteContentParser.parse(rawText)

        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: currentTextColor,
            .paragraphStyle: bodyParagraphStyle
        ]
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: currentTextColor,
            .paragraphStyle: titleParagraphStyle
        ]

        if fullLength > 0 {
            let fullRange = NSRange(location: 0, length: fullLength)
            textStorage.beginEditing()
            textStorage.setAttributes(bodyAttrs, range: fullRange)
            if let titleRange = parsed.titleUTF16Range,
               NSMaxRange(titleRange) <= fullLength {
                textStorage.setAttributes(titleAttrs, range: titleRange)
            }
            textStorage.endEditing()
        }

        syncTypingAttributes(parsed: parsed)
    }

    /// 保持输入光标处的 typingAttributes 与所在行样式同步
    private func syncTypingAttributes(parsed: ParsedNoteContent? = nil) {
        guard !textView.hasMarkedText() else { return }
        let resolved = parsed ?? NoteContentParser.parse(textView.string)
        let cursorLocation = textView.selectedRange().location

        if let titleRange = resolved.titleUTF16Range,
           cursorLocation <= NSMaxRange(titleRange) {
            textView.typingAttributes = [
                .font: titleFont,
                .foregroundColor: currentTextColor,
                .paragraphStyle: titleParagraphStyle
            ]
        } else {
            textView.typingAttributes = [
                .font: bodyFont,
                .foregroundColor: currentTextColor,
                .paragraphStyle: bodyParagraphStyle
            ]
        }
    }

    // MARK: - 动效反馈
    private func shakeWindow() {
        guard let window = view.window else { return }
        let numberOfShakes = 3
        let duration: TimeInterval = 0.25
        let vigour: CGFloat = 0.03

        let frame = window.frame
        let shakeAnimation = CAKeyframeAnimation()
        let path = CGMutablePath()
        path.move(to: CGPoint(x: frame.minX, y: frame.minY))

        for _ in 0..<numberOfShakes {
            path.addLine(to: CGPoint(x: frame.minX - frame.size.width * vigour, y: frame.minY))
            path.addLine(to: CGPoint(x: frame.minX + frame.size.width * vigour, y: frame.minY))
        }
        path.closeSubpath()
        shakeAnimation.path = path
        shakeAnimation.duration = duration
        window.animations = ["frameOrigin": shakeAnimation]
        window.animator().setFrameOrigin(frame.origin)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
