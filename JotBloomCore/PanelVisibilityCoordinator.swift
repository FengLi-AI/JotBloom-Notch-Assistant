import Foundation

@MainActor
public protocol PanelPresenting: AnyObject {
    @discardableResult
    func present() -> Bool
    func dismiss()
    func prepareForDismissal() -> Bool
    var isParked: Bool { get }
    func resumeFromStrip()
}

public extension PanelPresenting {
    func prepareForDismissal() -> Bool { true }
    var isParked: Bool { false }
    func resumeFromStrip() {}
}

@MainActor
public protocol ActivatableApplication: AnyObject {
    var bundleIdentifier: String? { get }
    var isTerminated: Bool { get }

    @discardableResult
    func activateForJotBloom() -> Bool
}

@MainActor
public protocol FrontmostApplicationProviding: AnyObject {
    func frontmostApplication() -> ActivatableApplication?
}

@MainActor
public final class PanelVisibilityCoordinator {
    public private(set) var isVisible = false
    public var onVisibilityChanged: ((Bool) -> Void)?

    private let panel: PanelPresenting
    private let frontmostApplicationProvider: FrontmostApplicationProviding
    private let ownBundleIdentifier: String
    private var previousApplication: ActivatableApplication?

    public init(
        panel: PanelPresenting,
        frontmostApplicationProvider: FrontmostApplicationProviding,
        ownBundleIdentifier: String
    ) {
        self.panel = panel
        self.frontmostApplicationProvider = frontmostApplicationProvider
        self.ownBundleIdentifier = ownBundleIdentifier
    }

    public func show() {
        if isVisible {
            guard panel.isParked else { return }
            // Capture the application the user is now working in. The one
            // that opened the panel before parking may be minutes out of date.
            let candidate = frontmostApplicationProvider.frontmostApplication()
            previousApplication = candidate?.bundleIdentifier == ownBundleIdentifier ? nil : candidate
            panel.resumeFromStrip()
            return
        }

        let candidate = frontmostApplicationProvider.frontmostApplication()
        previousApplication = candidate?.bundleIdentifier == ownBundleIdentifier ? nil : candidate

        guard panel.present() else {
            previousApplication = nil
            return
        }

        isVisible = true
        onVisibilityChanged?(true)
    }

    public func hide(restoreFocus: Bool = true) {
        guard isVisible else { return }
        guard panel.prepareForDismissal() else { return }

        let fromStrip = panel.isParked
        isVisible = false
        panel.dismiss()
        onVisibilityChanged?(false)

        defer { previousApplication = nil }
        guard restoreFocus, !fromStrip,
              let previousApplication,
              !previousApplication.isTerminated else {
            return
        }

        previousApplication.activateForJotBloom()
    }

    public func toggle() {
        if isVisible && !panel.isParked { hide() } else { show() }
    }
}
