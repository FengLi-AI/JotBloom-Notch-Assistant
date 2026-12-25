import Foundation

/// Audio I/O activity is only a hint. Limit attribution to selected media
/// apps and unambiguous helpers, then filter short sounds and track changes.
public struct MediaPresence: Sendable {
    public struct Output: Sendable {
        public let pid: Int32
        public let identifier: String?
        public init(_ pid: Int32, _ identifier: String?) { self.pid = pid; self.identifier = identifier }
    }
    private static let players: Set<String> = [
        "com.apple.music", "com.apple.tv", "com.apple.quicktimeplayerx", "com.apple.podcasts",
        "com.spotify.client", "org.videolan.vlc", "com.colliderli.iina", "io.mpv",
        "com.netease.163music", "com.netease.cloudmusic", "com.tencent.qqmusicmac", "com.tencent.qqmusic",
        "com.bytedance.music", "com.bytedance.sodamusic", "com.bytedance.douyinmusic",
        "com.bilibili.bilibili", "tv.danmaku.bilianime", "com.kugoumac.kugou", "com.apple.safari",
        "com.google.chrome", "com.microsoft.edgemac", "company.thebrowser.browser", "org.mozilla.firefox",
        "com.brave.browser", "com.operasoftware.opera", "com.vivaldi.vivaldi", "com.apple.safaritechnologypreview"
    ]
    private var candidate: MediaIndicator?
    private var since: TimeInterval = 0
    public private(set) var current: MediaIndicator?
    public init() {}

    public static func eligible(_ identifier: String, additional: Set<String>) -> Bool {
        players.contains(identifier.lowercased()) || additional.contains(identifier)
    }

    public static func match(outputs: [Output], apps: [MediaIndicator], additional: Set<String> = []) -> [MediaIndicator] {
        let eligible = apps.filter { Self.eligible($0.identifier, additional: additional) }
        var active: [MediaIndicator] = []
        for output in outputs {
            let exact = eligible.filter { $0.pid == output.pid }
            let matches: [MediaIndicator]
            if exact.count == 1 { matches = exact }
            else if let name = output.identifier?.lowercased(), !name.isEmpty {
                matches = eligible.filter {
                    let id = $0.identifier.lowercased()
                    return name == id || name.hasPrefix(id + ".") || name.hasPrefix(id + " helper")
                }
            } else { continue }
            if matches.count == 1 && !active.contains(matches[0]) { active.append(matches[0]) }
        }
        return active
    }

    public mutating func sample(_ outputs: [MediaIndicator], at now: TimeInterval) -> MediaIndicator? {
        guard outputs.count <= 1 else {
            candidate = nil; current = nil; since = now
            return nil
        }
        let next = outputs.first
        if next != candidate {
            candidate = next
            since = now
            if next != nil, current != next { current = nil }
        }
        if now - since >= (next == nil ? 1.7 : 0.8) { current = next }
        return current
    }
}
