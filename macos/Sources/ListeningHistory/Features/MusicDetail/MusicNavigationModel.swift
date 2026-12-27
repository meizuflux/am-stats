import Foundation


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

    func open(_ route: MusicRoute, from origin: MusicOriginState? = nil) {
        self.origin = origin
        stack = [route]
    }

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

    @discardableResult
    func close() -> MusicOriginState? {
        let restored = origin
        stack.removeAll()
        origin = nil
        return restored
    }
}
