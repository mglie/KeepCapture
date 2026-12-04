import Foundation

/// 笔记图片附件模型
struct NoteAttachment {
    let id = UUID()
    let data: Data
    let filename: String
    let mimeType: String
}

/// 解析后的笔记标题与正文结构
struct ParsedNoteContent: Equatable {
    let title: String
    let body: String
    /// 当存在有效标题时，表示第一行标题在原始文本中的 UTF-16 范围（用于输入框实时加粗预览）
    let titleUTF16Range: NSRange?
}

/// 统一标题/正文解析器（UI 实时预览与 Keep 后台保存共享同一套规则）
/// 规则：
/// - 只要存在换行且第一行非空，即将第一行识别为标题，后续有效内容为正文（自动去除标题后的纯空行；若换行后尚无正文，则正文为空）；
/// - 无换行、或第一行为纯空白行时，标题为空，有效内容全部写入正文。
enum NoteContentParser {
    static func parse(_ rawText: String) -> ParsedNoteContent {
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ParsedNoteContent(title: "", body: "", titleUTF16Range: nil)
        }

        // 查找首个换行符（支持 \r\n、\n、\r）
        guard let firstNewlineIndex = rawText.firstIndex(where: { $0.isNewline }) else {
            // 无任何换行：整体作为正文
            return ParsedNoteContent(title: "", body: rawText, titleUTF16Range: nil)
        }

        let firstLine = rawText[..<firstNewlineIndex]
        let afterNewlineIndex = rawText.index(after: firstNewlineIndex)
        let remainder = rawText[afterNewlineIndex...]

        let firstLineTrimmed = firstLine.trimmingCharacters(in: .whitespaces)
        let remainderTrimmed = remainder.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. 第一行留空：视为显式无标题纯正文，裁剪开头纯空行
        if firstLineTrimmed.isEmpty {
            let cleanedBody = dropLeadingEmptyLines(from: remainder)
            return ParsedNoteContent(title: "", body: cleanedBody, titleUTF16Range: nil)
        }

        // 2. 第一行非空且已回车换行：第一行即作为标题；若后续无非空正文则正文为空，否则裁剪紧跟标题的纯空行（保留正文首行缩进）
        let cleanedBody = remainderTrimmed.isEmpty ? "" : dropLeadingEmptyLines(from: remainder)
        let titleRange = NSRange(rawText.startIndex..<firstNewlineIndex, in: rawText)
        return ParsedNoteContent(title: firstLineTrimmed, body: cleanedBody, titleUTF16Range: titleRange)
    }

    /// 去除开头连续的纯空白行，但保留第一条非空正文行的前导空格缩进
    private static func dropLeadingEmptyLines(from substring: Substring) -> String {
        var cursor = substring.startIndex
        while cursor < substring.endIndex {
            if let nl = substring[cursor...].firstIndex(where: { $0.isNewline }) {
                let line = substring[cursor..<nl]
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    cursor = substring.index(after: nl)
                    continue
                }
            }
            break
        }
        return String(substring[cursor...])
    }
}

/// 错误类型定义
enum KeepError: LocalizedError {
    case emptyContent
    case browserNotRunning(String)
    case notLoggedIn
    case networkError(String)
    case scriptExecutionFailed(String)
    /// 文字已写入 Keep（已提交），但图片未能上传
    case textSavedImageFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .emptyContent:
            return "输入内容不能为空"
        case .browserNotRunning(let browser):
            return "\(browser) 尚未运行，请先启动浏览器"
        case .notLoggedIn:
            return "Google Keep 未登录，请先在浏览器中登录"
        case .networkError(let msg):
            return "网络异常：\(msg)"
        case .scriptExecutionFailed(let msg):
            return "保存失败：\(msg)"
        case .textSavedImageFailed(let msg):
            return "文字已存入 Keep，图片未上传（\(msg)），再次保存仅上传图片"
        case .cancelled:
            return "操作已取消"
        }
    }
}

/// Keep 保存服务接口协议
protocol KeepServiceProtocol: AnyObject {
    func saveNote(text: String, images: [NoteAttachment], completion: @escaping (Result<Void, KeepError>) -> Void)
}

extension KeepServiceProtocol {
    func saveNote(text: String, completion: @escaping (Result<Void, KeepError>) -> Void) {
        saveNote(text: text, images: [], completion: completion)
    }
}

/// 阶段二：本地模拟保存服务
final class MockKeepService: KeepServiceProtocol {
    static let shared = MockKeepService()
    
    /// 用于测试失败分支的调试开关
    var simulateFailure: Bool = false
    
    private init() {}
    
    func saveNote(text: String, images: [NoteAttachment], completion: @escaping (Result<Void, KeepError>) -> Void) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else {
            completion(.failure(.emptyContent))
            return
        }
        
        // 模拟 0.4 秒网络/外部交互延迟
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self = self else { return }
            if self.simulateFailure {
                completion(.failure(.scriptExecutionFailed("模拟保存失败（用于测试重试逻辑）")))
            } else {
                NSLog("[MockKeepService] 成功模拟保存笔记，文字长度：%d，图片数：%d", text.count, images.count)
                completion(.success(()))
            }
        }
    }
}
