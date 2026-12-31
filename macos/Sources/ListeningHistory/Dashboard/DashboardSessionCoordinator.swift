import Foundation

@MainActor
final class DashboardSessionCoordinator {
    private let store: SessionStateStore
    private let saved: SessionState?
    private var lastFrameSave = Date.distantPast
    private(set) var isRestoring = false

    init(store: SessionStateStore) {
        self.store = store
        saved = store.load()
    }

    var savedFrame: SessionState.Frame? { saved?.windowFrame }

    func restore(afterImport: Bool, apply: (SessionState) -> Void, fallback: () -> Void) {
        guard !afterImport, let saved else {
            fallback()
            return
        }
        isRestoring = true
        defer { isRestoring = false }
        apply(saved)
    }

    func save(frameOnly: Bool, capturing: Bool, animating: Bool, snapshot: () -> SessionState?) {
        guard !isRestoring, !capturing, !animating else { return }
        if frameOnly {
            let now = Date()
            guard now.timeIntervalSince(lastFrameSave) >= 0.4 else { return }
            lastFrameSave = now
        }
        guard let state = snapshot() else { return }
        store.save(state)
    }

    func resolvePeriod(_ saved: SessionState.Period, in store: DashboardStore) -> ListeningPeriod? {
        guard saved.kind == "year" else { return nil }
        return ListeningPeriod.years(in: store).first {
            $0.days.lowerBound == saved.lowerDay && $0.days.upperBound == saved.upperDay
        }
    }
}
