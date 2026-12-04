import Foundation
import AppKit

/// 基于 AppleScript 控制已登录浏览器的 Keep 真实保存服务
final class AppleScriptKeepService: KeepServiceProtocol {
    static let shared = AppleScriptKeepService()
    
    private init() {}
    
    func saveNote(text: String, images: [NoteAttachment], completion: @escaping (Result<Void, KeepError>) -> Void) {
        let parsed = NoteContentParser.parse(text)
        guard !parsed.title.isEmpty || !parsed.body.isEmpty || !images.isEmpty else {
            completion(.failure(.emptyContent))
            return
        }
        if !images.isEmpty {
            completion(.failure(.scriptExecutionFailed("Chrome AppleScript 模式暂不支持图片附件，请使用内置引擎")))
            return
        }

        // 使用 Base64 安全传输标题与正文，彻底避免双引号、换行、中文、Emoji 或反斜杠引发的 AppleScript 语法注入问题
        let base64Title = Data(parsed.title.utf8).base64EncodedString()
        let base64Body = Data(parsed.body.utf8).base64EncodedString()

        // 在全局后台线程执行 AppleScript，避免阻塞主线程 UI
        DispatchQueue.global(qos: .userInitiated).async {
            let scriptSource = AppleScriptKeepService.generateChromeScript(base64Title: base64Title, base64Body: base64Body)
            
            var errorInfo: NSDictionary?
            guard let script = NSAppleScript(source: scriptSource) else {
                DispatchQueue.main.async {
                    completion(.failure(.scriptExecutionFailed("AppleScript 编译失败")))
                }
                return
            }

            let descriptor = script.executeAndReturnError(&errorInfo)
            
            if let error = errorInfo {
                let errorNumber = error[NSAppleScript.errorNumber] as? Int ?? 0
                let errorMessage = error[NSAppleScript.errorMessage] as? String ?? "未知 AppleScript 错误"
                
                DispatchQueue.main.async {
                    // -1743 表示 macOS 系统拒绝或用户未授权自动化控制权限
                    if errorNumber == -1743 {
                        completion(.failure(.scriptExecutionFailed("macOS 自动化权限未授予。请在「系统设置 -> 隐私与安全性 -> 自动化」中允许 Keep Capture 控制 Google Chrome")))
                    } else if errorNumber == -600 {
                        completion(.failure(.browserNotRunning("Google Chrome")))
                    } else {
                        completion(.failure(.scriptExecutionFailed("[\(errorNumber)] \(errorMessage)")))
                    }
                }
                return
            }

            guard let rawResult = descriptor.stringValue else {
                DispatchQueue.main.async {
                    completion(.failure(.scriptExecutionFailed("脚本未返回执行结果")))
                }
                return
            }

            // 解析 JSON 结果
            let parseResult = AppleScriptKeepService.parseScriptResponse(rawResult)
            DispatchQueue.main.async {
                switch parseResult {
                case .success:
                    completion(.success(()))
                case .failure(let err):
                    completion(.failure(err))
                }
            }
        }
    }

    private static func parseScriptResponse(_ rawJson: String) -> Result<Void, KeepError> {
        guard let data = rawJson.data(using: .utf8) else {
            return .failure(.scriptExecutionFailed("返回格式错误: \(rawJson)"))
        }

        struct ScriptResponse: Decodable {
            let success: Bool
            let error: String?
            let message: String?
        }

        do {
            let response = try JSONDecoder().decode(ScriptResponse.self, from: data)
            if response.success {
                return .success(())
            } else {
                let errCode = response.error ?? ""
                let errMsg = response.message ?? "未知错误"
                
                switch errCode {
                case "CHROME_NOT_RUNNING":
                    return .failure(.browserNotRunning("Google Chrome"))
                case "NOT_LOGGED_IN":
                    return .failure(.notLoggedIn)
                case "JS_EXECUTION_DENIED":
                    return .failure(.scriptExecutionFailed(errMsg))
                default:
                    return .failure(.scriptExecutionFailed(errMsg))
                }
            }
        } catch {
            return .failure(.scriptExecutionFailed("解析响应失败: \(rawJson)"))
        }
    }

    /// 兼容旧签名：仅传入正文 Base64
    static func generateChromeScript(base64Text: String) -> String {
        return generateChromeScript(base64Title: "", base64Body: base64Text)
    }

    /// 生成用于控制 Google Chrome 的健壮 AppleScript（支持标题与正文分别注入）
    static func generateChromeScript(base64Title: String, base64Body: String) -> String {
        return """
        -- 1. 检查 Google Chrome 是否正在运行
        if not (application "Google Chrome" is running) then
            return "{\\"success\\":false,\\"error\\":\\"CHROME_NOT_RUNNING\\",\\"message\\":\\"Google Chrome 尚未启动，请先打开 Chrome 浏览器\\"}"
        end if

        tell application "Google Chrome"
            -- 2. 检索是否已有 keep.google.com 标签页
            set foundTab to missing value
            repeat with w in windows
                repeat with t in tabs of w
                    if URL of t contains "keep.google.com" then
                        set foundTab to t
                        exit repeat
                    end if
                end repeat
                if foundTab is not missing value then exit repeat
            end repeat

            -- 3. 若无 Keep 标签页，在首个窗口新建后台标签页
            set createdNewTab to false
            if foundTab is missing value then
                if (count of windows) is 0 then
                    make new window
                end if
                set foundTab to (make new tab at end of tabs of window 1 with properties {URL:"https://keep.google.com"})
                set createdNewTab to true
            end if
        end tell

        -- 若新建了标签页，等待其完成加载
        if createdNewTab then
            set waitCount to 0
            repeat while waitCount < 30
                tell application "Google Chrome"
                    set isLoading to loading of foundTab
                end tell
                if not isLoading then exit repeat
                delay 0.2
                set waitCount to waitCount + 1
            end repeat
            delay 0.6
        end if

        -- 4. 检查是否在 Google 登录跳转页
        tell application "Google Chrome"
            set currentURL to URL of foundTab
        end tell
        if currentURL contains "accounts.google.com" or currentURL contains "signin" then
            return "{\\"success\\":false,\\"error\\":\\"NOT_LOGGED_IN\\",\\"message\\":\\"Google Keep 尚未登录，请先在 Chrome 中登录 Google 账号\\"}"
        end if

        -- 5. 第一步：点击以展开记事输入框
        set expandJS to "
        (function() {
            var activeBody = document.querySelector('div[contenteditable=\\\"true\\\"][role=\\\"textbox\\\"][aria-label*=\\\"记事\\\"], div[contenteditable=\\\"true\\\"][role=\\\"textbox\\\"][aria-label*=\\\"Note\\\"], div[contenteditable=\\\"true\\\"][role=\\\"textbox\\\"][aria-label*=\\\"memo\\\"]');
            if (activeBody) return 'ALREADY_EXPANDED';
            
            var promptBox = document.querySelector('[placeholder*=\\\"添加记事\\\"], [placeholder*=\\\"Take a note\\\"], [placeholder*=\\\"记事\\\"], div[role=\\\"button\\\"][aria-label*=\\\"记事\\\"], div[role=\\\"button\\\"][aria-label*=\\\"Take a note\\\"], div[contenteditable=\\\"true\\\"]');
            if (promptBox) {
                promptBox.click();
                return 'CLICKED';
            }
            return 'PROMPT_NOT_FOUND';
        })();
        "

        tell application "Google Chrome"
            try
                set expandResult to execute foundTab javascript expandJS
            on error errMsg
                return "{\\"success\\":false,\\"error\\":\\"JS_EXECUTION_DENIED\\",\\"message\\":\\"请在 Chrome 菜单栏开启权限：视图 -> 开发者 -> 勾选「允许来自 Apple 脚本的 JavaScript 事件」\\"}"
            end try
        end tell

        delay 0.3

        -- 6. 第二步：解码 Base64 分别插入标题与正文并关闭
        set saveJS to "
        (function() {
            try {
                function decodeB64(b64) {
                    if (!b64) return '';
                    var bin = atob(b64);
                    var bytes = new Uint8Array(bin.length);
                    for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
                    return new TextDecoder().decode(bytes);
                }
                function insertText(el, val) {
                    el.focus();
                    var inserted = document.execCommand('insertText', false, val);
                    if (!inserted) { el.innerText = val; }
                    el.dispatchEvent(new Event('input', { bubbles: true }));
                    el.dispatchEvent(new Event('change', { bubbles: true }));
                }
                var titleText = decodeB64(\\"\(base64Title)\\");
                var bodyText = decodeB64(\\"\(base64Body)\\");

                var noteBody = document.querySelector('div[contenteditable=\\\"true\\\"][role=\\\"textbox\\\"][aria-label*=\\\"记事\\\"], div[contenteditable=\\\"true\\\"][role=\\\"textbox\\\"][aria-label*=\\\"Note\\\"], div[contenteditable=\\\"true\\\"][role=\\\"textbox\\\"][aria-label*=\\\"memo\\\"]')
                    || document.querySelector('div[contenteditable=\\\"true\\\"][role=\\\"textbox\\\"]');

                if (!noteBody) {
                    var allEditable = document.querySelectorAll('div[contenteditable=\\\"true\\\"]');
                    if (allEditable.length > 0) {
                        noteBody = allEditable[allEditable.length - 1];
                    }
                }

                if (!noteBody) {
                    return JSON.stringify({ success: false, error: 'NO_NOTE_BODY', message: '未找到展开的记事正文框' });
                }

                if (titleText.length > 0) {
                    var noteTitle = document.querySelector('div[contenteditable=\\\"true\\\"][role=\\\"textbox\\\"][aria-label*=\\\"标题\\\"], div[contenteditable=\\\"true\\\"][role=\\\"textbox\\\"][aria-label*=\\\"標題\\\"], div[contenteditable=\\\"true\\\"][role=\\\"textbox\\\"][aria-label*=\\\"Title\\\"], div[contenteditable=\\\"true\\\"][role=\\\"textbox\\\"][aria-label*=\\\"title\\\"]');
                    if (noteTitle && noteTitle !== noteBody) {
                        insertText(noteTitle, titleText);
                    } else {
                        bodyText = bodyText.length > 0 ? (titleText + '\\n' + bodyText) : titleText;
                    }
                }

                if (bodyText.length > 0) {
                    insertText(noteBody, bodyText);
                }

                var buttons = Array.from(document.querySelectorAll('div[role=\\\"button\\\"]'));
                var closeBtn = buttons.find(function(b) {
                    var text = (b.innerText || b.textContent || '').trim();
                    var aria = b.getAttribute('aria-label') || '';
                    return text === '关闭' || text === 'Close' || aria.indexOf('关闭') !== -1 || aria.indexOf('Close') !== -1;
                });

                if (closeBtn) {
                    closeBtn.click();
                } else {
                    noteBody.blur();
                    document.body.click();
                }

                return JSON.stringify({ success: true });
            } catch (e) {
                return JSON.stringify({ success: false, error: 'EXCEPTION', message: e.toString() });
            }
        })();
        "

        tell application "Google Chrome"
            set saveResult to execute foundTab javascript saveJS
        end tell

        return saveResult
        """
    }
}
