import Foundation

/// 笔记图片附件模型
struct NoteAttachment {
    let id = UUID()
    let data: Data
    let filename: String
    let mimeType: String
}

/// 错误类型定义
enum KeepError: LocalizedError {
    case emptyContent
    case browserNotRunning(String)
    case notLoggedIn
    case networkError(String)
    case scriptExecutionFailed(String)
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
