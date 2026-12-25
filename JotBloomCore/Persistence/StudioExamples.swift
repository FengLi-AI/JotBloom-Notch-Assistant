#if DEBUG || JOTBLOOM_POLISH
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension PreviewWorkspace {
#if JOTBLOOM_POLISH
    /// Intentionally absent from the normal release. The preview cannot supply
    /// another location or a model to this installer.
    public func installExamplesIfNew() async throws -> Bool {
        guard self == .polish || self == .lab, Bundle.main.bundleIdentifier == rawValue else {
            throw SettingsError.unavailableDirectory
        }
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        return try await installExamplesIfNew(in: support)
    }
#endif

    /// Prepare a private store before any view model or background worker exists.
    /// The only eligible workspace contains exactly the ownership marker. Clearing
    /// individual items or even every table will never trigger another import.
    @discardableResult
    func installExamplesIfNew(in support: URL) async throws -> Bool {
        guard self == .polish || self == .lab else { throw SettingsError.unavailableDirectory }
        let root = try prepare(in: support)
        let files = FileManager.default
        guard try files.contentsOfDirectory(atPath: root.path) == [".studio-workspace"] else { return false }

        let scratch = root.appendingPathComponent(".samples-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        let store = try JotBloomStore(dataDirectoryURL: scratch)
        defer { store.close() }
        let examples = StudioExamples(store: store)
        try await examples.writeLibrary()
        try await examples.writeConversations()
        // Bookmarks must refer to the final location, never a temporary file.
        let material = root.appendingPathComponent("示例素材", isDirectory: true)
        try files.createDirectory(at: material, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        try await examples.writeMaterials(to: material)
        store.close()
        // Closing the sole SQLite connection checkpoints the WAL. Never merge
        // or replace a partially occupied destination.
        for file in [store.clipboardDirectoryURL, store.databaseURL] {
            try files.moveItem(at: file, to: root.appendingPathComponent(file.lastPathComponent))
        }
        return true
    }
}

private struct StudioExamples {
    let store: JotBloomStore
    private let now = Int64(Date().timeIntervalSince1970 * 1_000)
    private func ago(_ minutes: Int) -> Int64 { now - Int64(minutes) * 60_000 }

    func writeLibrary() async throws {
        let notes: [(InspirationCategory, String)] = [
            (.work, "在末班轮渡上拍蓝调时刻\n第一张让海平线穿过舷窗，第二张只留玻璃上晃动的灯。"),
            (.product, "让收藏的东西再出现一次\n周五收工前，从这周存下的片段里挑一条，问自己想不想继续。"),
            (.article, "为什么总记得一家店的门铃声？\n从旧书店的铜铃写起，采访三个每天都进出同一扇门的人。"),
            (.idea, "雨停后去天台，录一分钟城市的声音。"),
            (.product, "给读到一半的文章留一个线索\n回来的时候先看见上次画线的那句话，再回到原来的位置。"),
            (.work, "街角放映计划 · 海报试印\n用两张错开半帧的照片表现行驶中的电车，标题压在车窗边缘。先印 A5 小样。"),
            (.article, "散步地图的另一种画法\n不画捷径。标出长椅、常有猫的窗台、冬天能晒到太阳的人行道，还有最后一间亮灯的面包店。"),
            (.idea, "给明年的自己寄一张没有文字的明信片"),
            (.work, "一条街的十二种蓝\n同一时间、同一焦段，每个月只拍摄一张。把天空留在画面右上角。"),
            (.product, "双人共读时，用书签交换问题\n两个人都读到这一页以后，书签背面的留言才翻过来。"),
            (.article, "访谈提纲｜独立书店的第七年\n第一次有人把书带回来换是什么场景？\n哪本书一直没卖掉，你却舍不得撤下？\n如果搬到隔壁，最想保留哪一块地方？"),
            (.idea, "试着把今天拍到的三种影子排成一个小故事。"),
            (.work, "Blue Hour / 片尾字幕\n让字幕从站牌上的目的地开始，末班车开走时落到黑场。"),
            (.product, "按最近一次使用来整理画笔，给常用颜色留两个固定位置。"),
            (.article, "拍风的人\n从衣角、帘子、起飞的鸽子，到站台边握紧的车票。写看不见的东西，先记下它改变了什么。"),
            (.idea, "下次采访时带两张空白卡片，让对方先写一个想问我的问题。")
        ]
        for (index, entry) in notes.enumerated().reversed() {
            let stamp = ago(5 + index * index * 62)
            let saved = try await store.saveExternalInspiration(entry.1, timestampUTCms: stamp)
            _ = try await store.updateInspirationCategory(id: saved.id, category: entry.0, updatedAtUTCms: stamp)
        }

        let prompts: [(String, String)] = [
            ("把零散想法写成提纲", "从下面的片段中找出最值得展开的一个问题。给出开头、三个小节和结尾，每节引用一条原始素材，保留没想清楚的地方。"),
            ("保留语气，精简一半", "删掉下面文字里的重复信息和套话，保留具体的动作、数字与说话习惯。只给修改后的正文，长度约为原文的一半。"),
            ("会议纪要与待办", "把记录分为已决定、待确认和下一步。每条待办列出负责人和日期，原文没提到的写「待定」。"),
            ("散步拍摄的分镜", "根据地点、天气和可用时长，设计一条步行路线。按远景、中景、近景、收尾安排四张照片，写清机位、画面主角和备选构图。"),
            ("中英文界面文案", "给下列功能各写一组简体中文和美式英文文案。按钮从动词开始，错误提示说清原因和下一步，保留所有变量和占位符。"),
            ("采访前的五个追问", "阅读这份访谈材料，找出五个可以追问的细节。用开放式问题，请对方回到当时的具体场景，每次只问一件事。"),
            ("检查交互里的断点", "沿着首次进入、输入、提交、撤销、再次进入这条路径，列出可能丢失内容或让用户不知所措的位置。按影响大小排序，并给出可以复现的步骤。"),
            ("给邮件写一个清楚的标题", "从邮件里找出收件人需要做的事和截止时间。写三个不超过 20 字的主题，分别适用于同事、客户和公开邀请。"),
            ("本周复盘", "从这周的记录中提取一件值得继续的事、一件应该停下的事，以及一个下周能验证的猜想。保留原始证据。"),
            ("翻译产品更新说明", "Translate the release notes into concise English. Keep the feature names, keyboard shortcuts and Markdown structure exactly as supplied."),
            ("文章开头的三种写法", "围绕同一主题分别从场景、对话和一个反常识的问题开始写。每段限 80 字，不引入素材以外的人物或事实。"),
            ("整理阅读摘录", "按主题聚合这些摘录，注明原始出处。把作者观点和我的批注分开，最后留下两个需要再读原文的问题。")
        ]
        for (index, item) in prompts.enumerated().reversed() {
            let id = try await store.createPrompt(title: item.0, content: item.1, token: UUID().uuidString,
                                                   timestamp: ago(15 + index * index * 90))
            if [0, 1, 3, 6].contains(index) { try await store.setPromptFavorite(id: id, favorite: true) }
        }

        let snippets = [
            ("备忘录", "周六 16:30，码头旁的旧书店见。记得带两卷胶片。"),
            ("Safari", "https://developer.apple.com/design/"),
            ("Pages", "轮渡靠岸之前，玻璃上的倒影比窗外的城市亮了几秒。"),
            ("Figma", "#246BFD"),
            ("备忘录", "拍摄清单\n☐ 充满电的相机\n☐ 35mm 镜头和擦镜布\n☐ 录音笔、耳机、备用电池"),
            ("Safari", "https://github.com/FengLi-AI/JotBloom-Notch-Assistant"),
            ("Xcode", "let blueHour = Gradient(colors: [.indigo, .blue, .cyan])"),
            ("Pages", "Take the long way home."),
            ("备忘录", "🎞️ 把蓝调时刻那组照片的白平衡统一一下。"),
            ("邮件", "谢谢你分享的录音。周四前我会把剪好的片段发过来，涉及名字和地点的部分，我们一起听完再定。"),
            ("Safari", "https://www.swift.org/documentation/"),
            ("文本编辑", "刚才从地铁口出来，路面还湿着。站在路口等绿灯的三十秒里，街对面窗子里的灯一盏接一盏亮了起来。我低头拿出相机，车开过，光被水面拉成长长的一条。后来想起那天，记得最清楚的是按下快门之前的一小段安静。"),
            ("终端", "swift --version"),
            ("Numbers", "印刷数量\t纸张\t尺寸\n48\t米白书纸\tA5\n12\t半透明描图纸\tA4"),
            ("备忘录", "为展览选一张适合横幅裁切的封面。"),
            ("Safari", "https://www.apple.com.cn/mac/"),
            ("Pages", "「我们走到路的尽头，再各自选一条回家的路。」"),
            ("日历", "下周三下午两点，线上确认放映顺序和字幕。")
        ]
        for (index, clip) in snippets.enumerated().reversed() {
            _ = try store.upsertClipboardTextSynchronously(text: clip.1,
                contentType: clip.1.hasPrefix("https://") ? .link : .text,
                copiedAtUTCms: ago(2 + index * index * 7),
                sourceApplication: .init(name: clip.0, bundleIdentifier: nil))
        }
    }

    func writeConversations() async throws {
        typealias Exchange = (question: String, answer: String)
        let threads: [(title: String, age: Int, messages: [Exchange])] = [
            ("整理读书会的讨论问题", 12_540, [
                ("读书会这次想聊重读。怎么开场能让第一次来的人也有话说？",
                 "可以请每个人选一页过去折过角的书，只读第一行，再讲讲当时为什么停在这里。没带书的人也可以说一部看过两遍的电影。"),
                ("收尾呢？", "请大家把这次想留给未来自己的问题写在书签上，下次再翻到这一页时回答。")
            ]),
            ("展览邀请的英文版", 6_900, [
                ("翻译一下「天黑之前，在旧码头见」。作为明信片标题，短一点。", "Meet me at the old pier before dark."),
                ("不要人称，更像海报。", "Before Dark at the Old Pier\n\n上下分两行时，可以把 Before Dark 单独放大。")
            ]),
            ("手机相册里的散步路线", 3_215, [
                ("怎么挑 6 张照片讲完一次散步？",
                 "1. 出门时被什么吸引？\n2. 经过的第一处转弯。\n3. 停下来看的小东西。\n4. 途中遇见的人。\n5. 走得最远的地方。\n6. 回到起点，找一处已经变了的光线。"),
                ("如果只能留三张？", "留转弯、停下和返回。把出发的方向、途中遇到的意外、回来的变化连起来。")
            ]),
            ("把访谈提纲缩短到十五分钟", 1_690, [
                ("采访一家开了七年的独立书店。只有 15 分钟，希望能聊到具体的事。",
                 "前 3 分钟，挑一本放得最久的书，问它第一次上架的位置。\n\n中间 8 分钟，问最近一次为某位读者破例发生在什么时候。顺着当时的动作往下聊。\n\n最后 4 分钟，请店主说说如果搬家，最舍不得带走或留下什么。"),
                ("第一句直接怎么问？", "可以带我去看看，这家店里哪一本书和你一起待得最久吗？")
            ]),
            ("周末拍摄的备选路线", 240, [
                ("周六想在码头拍一组蓝调照片。如果下雨，有什么不绕路的替代地点？",
                 "先去候船厅靠窗的位置。隔着玻璃拍船灯，雨点能把远处的光晕打散。想换一个角度，可以去连廊下拍行人从亮处走进阴影。"),
                ("帮我缩成随手能看的清单。", "候船厅拍雨滴，连廊拍背影。等雨停，站在檐下补一张水面上的船灯。")
            ]),
            ("给一组照片取标题", 22, [
                ("照片拍的是末班船开走后还亮着灯的候船厅，想要三个不超过六个字的标题。",
                 "「最后一盏」把注意力放在灯上。\n「船走以后」给观众留一点故事。\n「再等一班」像一句没说完的话。"),
                ("我喜欢第二个。配一句展签吧。", "船走以后\n\n候船厅还亮着，像是有人忘了告诉它，今天不会再有下一班。")
            ])
        ]
        for (index, thread) in threads.enumerated() {
            for message in thread.messages {
                var turn = try await store.submitChat(message.question, token: UUID().uuidString, source: .aiChat)
                turn.answer = message.answer
                turn.status = .complete
                try await store.updateChat(turn)
                if index == 3 || index == 4, message.question == thread.messages.last?.question {
                    try await writeFinishedTask(for: turn, title: thread.title)
                }
            }
            let session = try await store.currentChatIdentity()
            try await store.renameChat(session, title: thread.title)
            // Keep timestamps useful for relative-date and long-list review.
            let timestamp = ago(thread.age)
            try store.performSync { db in
                try db.transaction {
                    let row = try db.prepare("UPDATE chat_sessions SET updated_at_utc_ms=? WHERE token=?", operation: "date_sample_thread")
                    try row.bind(timestamp, at: 1)
                    try row.bind(session, at: 2)
                    try row.executeDone()
                    let messages = try db.prepare("""
                        UPDATE chat_messages SET created_at_utc_ms=?
                        WHERE session_id=(SELECT id FROM chat_sessions WHERE token=?)
                        """, operation: "date_sample_turn")
                    try messages.bind(timestamp, at: 1)
                    try messages.bind(session, at: 2)
                    try messages.executeDone()
                }
            }
            try await store.newChat()
        }
    }

    /// Only persistence transitions. No runtime, tools, notification scheduling
    /// or provider are involved. Both tasks are terminal before the first launch.
    private func writeFinishedTask(for turn: ChatTurn, title: String) async throws {
        let task = try await store.createAssistantTask(id: UUID().uuidString, input: title, source: .chat,
            attachments: [], session: turn.session, turn: turn.token)
        let events: [(TaskTransitionEvent, String)] = [
            (.beginUnderstanding, "读取对话示例"), (.understoodWithPlan, "提取关键内容"),
            (.userConfirmedWork, "保留精简版"), (.executionStarted, "整理文字")
        ]
        for (event, label) in events {
            try await store.transitionAssistantTask(id: task.id, event: event, text: label)
        }
        try await store.finishExecution(id: task.id, summary: turn.answer)
    }

    func writeMaterials(to folder: URL) async throws {
        var references: [FileReference] = []
        let assets = try ClipboardAssetStore(dataDirectoryURL: store.dataDirectoryURL)
        func add(_ name: String, _ data: Data) throws {
            let url = folder.appendingPathComponent(name)
            try data.write(to: url, options: .withoutOverwriting)
            references.append(try FileReference.create(url: url))
        }
        try add("周末拍摄清单.txt", Data("码头，傍晚四点半集合\n\n相机、两卷胶片、录音笔\n候船厅 → 连廊 → 旧书店\n雨天在连廊下等船。".utf8))
        let palettes: [(String, [Int])] = [
            ("蓝调时刻", [0x102448, 0x144288, 0x2475ED, 0x61C6FC, 0xD4EFFD]),
            ("黄昏的玻璃", [0x433571, 0x835489, 0xDC7778, 0xFFAE74, 0xFFE6BC])
        ]
        for (index, palette) in palettes.enumerated() {
            let image = try colorCard(palette.1)
            try add(palette.0 + ".png", image.pngData)
            let names = try assets.writeNewImage(pngData: image.pngData, thumbnailPNGData: image.thumbnailPNGData)
            _ = try store.insertClipboardImageSynchronously(names: names, byteCount: image.byteCount,
                sha256: image.sha256, widthPixels: image.widthPixels, heightPixels: image.heightPixels,
                copiedAtUTCms: ago(index == 0 ? 14 : 220), sourceApplication: .init(name: "预览", bundleIdentifier: nil))
        }
        try add("旧书店访谈提纲.md", Data("# 旧书店访谈\n\n- 留在书架上最久的一本书\n- 你为读者破过什么例？\n- 搬家时最舍不得什么？".utf8))
        try add("放映顺序.csv", Data("场次,名称,时长（分钟）\n1,步行回家,8\n2,船走以后,12\n3,在街角,6".utf8))
        try await store.saveFileShelf(references)
    }

    private func colorCard(_ colors: [Int]) throws -> NormalizedClipboardImage {
        let failure = ClipboardImageNormalizationError.encodingFailed
        let width = colors.count * 160, height = 480
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw failure }
        for (index, rgb) in colors.enumerated() {
            let x = CGFloat(index * 160)
            context.setFillColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                                 blue: CGFloat(rgb & 255) / 255, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 160, height: 480))
            for n in 1...4 {
                context.setFillColor(gray: 1, alpha: CGFloat(n) / 5)
                context.fill(CGRect(x: x, y: CGFloat(4 - n) * 40, width: 160, height: 40))
            }
        }
        let data = NSMutableData()
        guard let card = context.makeImage(),
              let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw failure }
        CGImageDestinationAddImage(writer, card, nil)
        guard CGImageDestinationFinalize(writer) else { throw failure }
        return try SystemClipboardImageNormalizer().normalize(data as Data)
    }
}
#endif
