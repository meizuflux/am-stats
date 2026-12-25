import Foundation

extension MusicArtistBrowseEntry {
    // Dashboard rows are already indexed in memory. Only read immutable store inputs
    // so the preview remains all-time even when Home is filtered.
    static func preview(from store: DashboardStore) -> [Self] {
        var totals = [Int64](repeating: 0, count: store.artistNames.count)
        for entry in store.entries where entry.daysAgo >= 0 {
            totals[entry.artistIndex] = SafeMath.saturatingAdd(totals[entry.artistIndex], entry.milliseconds)
        }
        var names: [String: String] = [:]
        var merged: [String: Int64] = [:]
        for i in totals.indices where !store.artistIsUnknown[i] && totals[i] > 0 {
            let name = store.artistNames[i]
            guard let key = MusicIdentity.normalized(name) else { continue }
            if names[key] == nil { names[key] = name }
            merged[key] = SafeMath.saturatingAdd(merged[key] ?? 0, totals[i])
        }
        return names.map { Self(name: $0.value, creditedMilliseconds: merged[$0.key]) }
    }
}
