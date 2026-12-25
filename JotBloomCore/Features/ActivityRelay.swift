import Foundation

/// Incoming signals carry only one of these predefined events. No text,
/// URL, path, command, or decision can be injected by the sending app.
public enum ActivityRelay: String, CaseIterable, Sendable {
    case mail, claude, claudeInput = "claude-input", gemini, cursor, comfy, runninghub, failed
    case review, build, figma, feishu

    public var source: String {
        switch self {
        case .mail: return "邮件"
        case .claude, .claudeInput: return "Claude Code"
        case .gemini: return "Gemini CLI"
        case .cursor: return "Cursor"
        case .comfy: return "ComfyUI"
        case .runninghub: return "RunningHub"
        case .failed: return "创作工具"
        case .review, .build: return "GitHub"
        case .figma: return "Figma"
        case .feishu: return "飞书"
        }
    }
    public var title: String {
        switch self {
        case .mail: return "收到关注的来信"
        case .claudeInput: return "Claude Code 等你输入"
        case .claude, .cursor, .gemini: return source + " 有新回复"
        case .comfy, .runninghub: return source + " 已生成作品"
        case .failed: return "作品生成失败"
        case .review: return "有新的评审请求"
        case .build: return "关注的构建失败"
        case .figma: return "设计稿有新评论"
        case .feishu: return "关注的文档有新回复"
        }
    }
    public var kind: NotchNotice.Kind {
        switch self {
        case .mail: return .mail
        case .claudeInput: return .decision
        case .comfy, .runninghub: return .artwork
        case .failed, .build: return .failed
        default: return .reply
        }
    }
    public var key: String {
        "relay." + (self == .claudeInput ? "claude" : rawValue)
    }

    public func address(bundle: String) -> String { "\(bundle)://activity/\(rawValue)" }

    public static func parse(_ url: URL, bundle: String) -> Self? {
        guard url.absoluteString.utf8.count <= 130, !bundle.isEmpty else { return nil }
        return allCases.first { $0.address(bundle: bundle) == url.absoluteString }
    }
}

/// Compare only regular local export files. A new file must stop changing
/// across two subsequent probes. Never infer success from its mere existence.
public struct ExportWatch: Sendable {
    public struct File: Sendable, Equatable {
        public let bytes: Int64
        public let modified: Date
        public let inode: UInt64
        public init(bytes: Int64, modified: Date, inode: UInt64) {
            self.bytes = bytes
            self.modified = modified
            self.inode = inode
        }
    }
    public static let extensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "avif", "tiff", "gif", "exr", "mov", "mp4", "m4v", "mkv",
        "wav", "mp3", "m4a", "flac", "aac", "pdf", "psd", "ai", "blend", "zip"
    ]

    private var known: [URL: File]?
    private var tracking: [URL: Int] = [:]
    public var checking: Bool { !tracking.isEmpty }
    public init() {}

    public mutating func scan(_ files: [URL: File]) -> [URL] {
        defer { known = files }
        guard let known else { return [] }
        var complete: [URL] = []
        tracking = tracking.filter { files[$0.key] != nil }
        for (url, file) in files {
            if file != known[url] {
                tracking[url] = 0
            } else if let count = tracking[url] {
                if count > 0 {
                    tracking[url] = nil
                    if file.bytes > 0 { complete.append(url) }
                } else { tracking[url] = 1 }
            }
        }
        return complete.sorted { (files[$0]?.modified ?? .distantPast) < (files[$1]?.modified ?? .distantPast) }
    }
}
