import Foundation

// MARK: - Navigation stack

/// Back stack for artist → album → song detail browsing. Opening from a source
/// records the origin once. In-flow links push; Back pops to the previous detail
/// page, and Back from the first page returns the untouched origin state.
final class MusicNavigationModel {
    enum BackResult: Equatable, Sendable {
        case route(MusicRoute)
        case origin(MusicOriginState?)
        case none
    }

    private(set) var stack: [MusicRoute] = []
    private(set) var origin: MusicOriginState?

    var current: MusicRoute? { stack.last }
    var canGoBack: Bool { !stack.isEmpty }
    var depth: Int { stack.count }

    /// Opens a detail page from a source view. Any previous detail stack is
    /// replaced so the new origin is the one restored on Back.
    func open(_ route: MusicRoute, from origin: MusicOriginState? = nil) {
        self.origin = origin
        stack = [route]
    }

    /// Pushes an in-flow detail link. Repeating the current route is a no-op.
    @discardableResult
    func push(_ route: MusicRoute) -> Bool {
        guard stack.last != route else { return false }
        stack.append(route)
        return true
    }

    /// Replaces the current page, used when an ambiguous route's candidate
    /// picker resolves to an exact entity without stacking the picker twice.
    @discardableResult
    func replaceTop(with route: MusicRoute) -> Bool {
        guard stack.last != route else { return false }
        if stack.isEmpty {
            stack = [route]
        } else {
            stack[stack.count - 1] = route
        }
        return true
    }

    /// Pops one detail page, or closes the flow and returns the recorded origin.
    @discardableResult
    func back() -> BackResult {
        if stack.count > 1 {
            stack.removeLast()
            return .route(stack[stack.count - 1])
        }
        if stack.count == 1 {
            stack.removeAll()
            let restored = origin
            origin = nil
            return .origin(restored)
        }
        return .none
    }

    /// Closes the entire detail flow and hands back the origin state.
    @discardableResult
    func close() -> MusicOriginState? {
        let restored = origin
        stack.removeAll()
        origin = nil
        return restored
    }
}
