import AppKit

/// Mutable layout state for the docked music detail panel (slide animation,
/// temporary sidebar collapse, scroll anchoring).
@MainActor
final class MusicInspectorLayoutState {
    let settler = MotionSettler()
    var trailing: NSLayoutConstraint?
    var isOpen = false
    var docked = false
    /// The sidebar was collapsed only to let the panel dock; not the user's choice.
    var autoCollapsedSidebar = false
    var applyingSidebarChange = false
    var userToggledSidebar = false
    var anchor: (view: NSView, offset: CGFloat)?
    var frameObserver: NSObjectProtocol?
    var finishHide: (() -> Void)?
}
