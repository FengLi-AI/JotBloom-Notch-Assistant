import AppKit
import Carbon.HIToolbox
import SwiftUI
import JotBloomCore

@MainActor
protocol StudioToolMenuHost: AnyObject {
    var toolMenu: StudioToolMenu? { get set }
    var menuSurface: NSView? { get }
}

/// Only the trigger participates in SwiftUI. Tracking never writes to the editor
/// or panel model, and does not start a nested menu event loop.
struct StudioToolSwitcher: NSViewRepresentable {
    let order: [PanelSlot]
    let select: (PanelTab) -> Void
    let tasks: () -> Void

    func makeNSView(context: Context) -> StudioToolButton { StudioToolButton(frame: .zero) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: StudioToolButton, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateNSView(_ view: StudioToolButton, context: Context) {
        if view.order != order { view.dismissMenu() }
        view.order = order
        view.select = select
        view.tasks = tasks
    }

    static func dismantleNSView(_ view: StudioToolButton, coordinator: ()) { view.dismissMenu() }
}

final class StudioToolButton: NSButton {
    var order: [PanelSlot] = []
    var select: ((PanelTab) -> Void)?
    var tasks: (() -> Void)?
    private var host: StudioToolMenuHost? { window as? StudioToolMenuHost }
    private var hovering = false
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        title = ""
        target = self
        action = #selector(toggleMenu)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel("速记，切换工具")
        toolTip = "切换工具"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { toggleMenu() }
    override func mouseUp(with event: NSEvent) {}
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering || host?.toolMenu != nil else { return }
        NSColor.labelColor.withAlphaComponent(0.085).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow { dismissMenu() }
        super.viewWillMove(toWindow: newWindow)
    }

    func dismissMenu() { host?.toolMenu?.dismiss() }

    @objc private func toggleMenu() {
        guard let host, let surface = host.menuSurface else { return }
        if host.toolMenu != nil { dismissMenu(); return }
        let menu = StudioToolMenu(button: self, surface: surface)
        host.toolMenu = menu
        surface.addSubview(menu, positioned: .above, relativeTo: nil)
        toolTip = nil
        needsDisplay = true
        setAccessibilityExpanded(true)
        NSAccessibility.post(element: menu, notification: .created)
    }
}

final class StudioToolMenu: NSView {
    struct Item {
        let title: String
        let symbol: String
        let tab: PanelTab?

        static func items(for order: [PanelSlot]) -> [Item] {
            var result: [Item] = []
            for slot in order {
                guard let tab = PanelTab(rawValue: slot.rawValue) else { continue }
                result.append(Item(title: slot.studioTitle, symbol: slot.studioSymbol, tab: tab))
                if tab == .chat { result.append(Item(title: "镜子", symbol: "camera", tab: .mirror)) }
            }
            result.append(Item(title: "任务与提醒", symbol: "checklist", tab: nil))
            return result
        }
    }

    override var isFlipped: Bool { true }
    private weak var button: StudioToolButton?
    private var rows: [ToolRow] = []
    private(set) var highlighted: Int?
    private let separator = NSView()
    private let inset: CGFloat = 5
    private let gap: CGFloat = 8
    private let rowHeight: CGFloat

    init(button: StudioToolButton, surface: NSView) {
        self.button = button
        let items = Item.items(for: button.order)
        let anchor = button.convert(button.bounds, to: surface)
        let top = (surface.isFlipped ? anchor.maxY : surface.bounds.height - anchor.minY) + 5
        let available = surface.bounds.height - top - 12 - gap - 2 * inset
        rowHeight = min(28, max(1, floor(available / CGFloat(items.count))))
        let height = CGFloat(items.count) * rowHeight + gap + 2 * inset
        let y = surface.isFlipped ? top : surface.bounds.height - top - height
        super.init(frame: NSRect(x: anchor.minX.rounded(), y: y.rounded(), width: 156, height: height))
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
        setAccessibilityLabel("切换工具")
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        layer?.masksToBounds = false
        layer?.shadowOffset = CGSize(width: 0, height: -5)
        layer?.shadowRadius = 11
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 14, cornerHeight: 14, transform: nil)
        separator.wantsLayer = true
        addSubview(separator)
        for (index, item) in items.enumerated() {
            var origin = inset + CGFloat(index) * rowHeight
            if index == items.count - 1 {
                separator.frame = CGRect(x: 14, y: origin + gap / 2, width: bounds.width - 28, height: 0.5)
                origin += gap
            }
            let rect = CGRect(x: inset, y: origin, width: bounds.width - inset * 2, height: rowHeight)
            let row = ToolRow(item: item, frame: rect)
            row.perform = { [weak self] in self?.commit(index) }
            rows.append(row)
            addSubview(row)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect,
                                                              .activeAlways, .enabledDuringMouseDrag],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A new popup can inherit exactly the process appearance, in which
        // case AppKit does not issue an appearance-change callback.
        if window != nil { updateColors() }
    }

    private func updateColors() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = (dark ? NSColor(red: 0.124, green: 0.126, blue: 0.146, alpha: 1)
                                  : NSColor(white: 0.995, alpha: 1)).cgColor
        layer?.borderColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(dark ? 0.2 : 0.13).cgColor
        layer?.shadowOpacity = dark ? 0.48 : 0.18
        separator.layer?.backgroundColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.17).cgColor
    }

    func dismiss() {
        guard let host = window as? StudioToolMenuHost, host.toolMenu === self else { return }
        host.toolMenu = nil
        button?.toolTip = "切换工具"
        button?.setAccessibilityExpanded(false)
        button?.needsDisplay = true
        NSAccessibility.post(element: self, notification: .uiElementDestroyed)
        removeFromSuperview()
    }

    override func mouseExited(with event: NSEvent) { highlight(nil) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    private func commit(_ index: Int) {
        guard let button, superview != nil else { return }
        dismiss()
        if let tab = rows[index].item.tab { button.select?(tab) }
        else { button.tasks?() }
    }

    private func highlight(_ index: Int?) {
        guard index != highlighted else { return }
        if let highlighted { rows[highlighted].active = false }
        if let index { rows[index].active = true }
        highlighted = index
    }

    /// The window also delivers press–drag–release from the trigger. Always
    /// resolve the release independently of the last coalesced move.
    func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown:
            if event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                switch Int(event.keyCode) {
                case kVK_Escape: dismiss()
                case kVK_DownArrow: highlight(((highlighted ?? -1) + 1) % rows.count)
                case kVK_UpArrow: highlight(((highlighted ?? 0) + rows.count - 1) % rows.count)
                case kVK_Home: highlight(0)
                case kVK_End: highlight(rows.count - 1)
                case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space: if let highlighted { commit(highlighted) }
                case kVK_Tab: dismiss(); return false
                default: break
                }
                return true
            }
            dismiss()
            return false
        case .mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp,
             .rightMouseDown, .otherMouseDown, .scrollWheel:
            let point = convert(event.locationInWindow, from: nil)
            let inside = bounds.contains(point)
            let hit = inside ? rows.firstIndex { $0.frame.contains(point) } : nil
            if event.type == .mouseMoved || event.type == .leftMouseDragged {
                highlight(hit)
                return inside || event.type == .leftMouseDragged
            }
            if event.type == .scrollWheel { return inside }
            if event.type == .leftMouseUp {
                let trigger = button.map { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) } ?? false
                if let hit { commit(hit) }
                else if !inside && !trigger { dismiss() }
                return true
            }
            if !inside { dismiss() } else { highlight(hit) }
            // A click intended to dismiss must not save or paste underneath.
            return true
        default: return false
        }
    }
}

private final class ToolRow: NSView {
    let item: StudioToolMenu.Item
    var perform: (() -> Void)?
    var active = false { didSet { needsDisplay = true } }
    private let idle: Artwork
    private let selected: Artwork

    // Keep the two visual states ready. Updating a text field or re-tinting
    // an image view on every crossing invalidates AppKit layout mid-tracking.
    private struct Artwork {
        let icon: NSImage?
        let check: NSImage?
        let title: NSAttributedString

        init(_ item: StudioToolMenu.Item, active: Bool) {
            func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight, _ tint: NSColor) -> NSImage? {
                let style = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
                    .applying(.init(paletteColors: [active ? .white : tint]))
                return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(style)
            }
            icon = symbol(item.symbol, 13, .medium, NSColor(StudioPalette.secondary))
            check = item.tab == .inspiration ? symbol("checkmark", 11, .bold, .systemBlue) : nil
            title = NSAttributedString(string: item.title, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: active ? NSColor.white : NSColor.labelColor
            ])
        }
    }

    init(item: StudioToolMenu.Item, frame: CGRect) {
        self.item = item
        idle = Artwork(item, active: false)
        selected = Artwork(item, active: true)
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(item.title)
        setAccessibilitySelected(item.tab == .inspiration)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        if active {
            NSColor(red: 0.06, green: 0.40, blue: 0.97, alpha: 1).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        }
        let art = active ? selected : idle
        func drawIcon(_ image: NSImage?, centerX: CGFloat) {
            guard let image else { return }
            let origin = CGPoint(x: centerX - image.size.width / 2, y: bounds.midY - image.size.height / 2)
            image.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
        }
        drawIcon(art.icon, centerX: 18)
        drawIcon(art.check, centerX: bounds.width - 18)
        art.title.draw(at: CGPoint(x: 36, y: ((bounds.height - art.title.size().height) / 2).rounded()))
    }

    override func accessibilityPerformPress() -> Bool {
        guard window != nil else { return false }
        perform?()
        return true
    }
}
