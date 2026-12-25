import AppKit
import SwiftUI

struct ListeningRhythm: Equatable {
    let weekdays: [Int64]
    let hours: [Int64]

    init(snapshot: DashboardSnapshot, period: ListeningPeriod?, archive: TopographyArchive?) {
        var days = [Int64](repeating: 0, count: 7)
        for (offset, day) in snapshot.dailySeries.enumerated() {
            // Monday is four days after the Unix epoch's Thursday.
            let index = ((snapshot.windowStartDayNumber + offset + 3) % 7 + 7) % 7
            days[index] = SafeMath.saturatingAdd(days[index], day.milliseconds)
        }
        weekdays = days
        guard snapshot.selectedArtistIndex == nil, snapshot.range == .allTime,
              let archive, archive.hasUsableShape else { hours = []; return }
        guard let period else { hours = archive.byHour; return }
        guard let year = archive.byYear[String(period.startYear)] else { hours = []; return }
        switch period.kind {
        case .year:
            hours = year.monthHour.reduce([Int64](repeating: 0, count: 24)) { total, row in
                zip(total, row).map { SafeMath.saturatingAdd($0, $1) }
            }
        case .month: hours = year.monthHour[period.startMonth - 1]
        case .era: hours = []
        }
    }
}

private struct RhythmChart: View {
    let title: String
    let values: [Int64]
    let labels: [String]
    @State private var hovered: Int?
    private var peak: Int { values.firstIndex(of: values.max() ?? 0) ?? 0 }

    var body: some View {
        let selected = hovered ?? peak
        let maximum = Double(max(1, values.max() ?? 1))
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Color(nsColor: Theme.textPrimary))
            Text("\(labels[selected])  ·  \(FormatSupport.formatDuration(milliseconds: values[selected]))")
                .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                .foregroundStyle(Color(nsColor: Theme.textSecondary))
            HStack(alignment: .bottom, spacing: values.count == 7 ? 8 : 2) {
                ForEach(values.indices, id: \.self) { i in
                    VStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(nsColor: i == selected ? Theme.raspberry : Theme.raspberrySoft)
                                .opacity(i == selected ? 1 : 0.52))
                            .frame(height: values[i] == 0 ? 0 : max(2, 78 * Double(values[i]) / maximum))
                            .frame(height: 78, alignment: .bottom)
                        Text(values.count == 7 ? labels[i] : "")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(nsColor: Theme.textTertiary))
                            .frame(height: 14)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { hovered = i } else if hovered == i { hovered = nil }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(labels[i])
                    .accessibilityValue(FormatSupport.formatDuration(milliseconds: values[i]))
                }
            }
            .overlay(alignment: .bottom) {
                if values.count == 24 {
                    HStack(spacing: 0) {
                        ForEach([0, 6, 12, 18], id: \.self) { hour in
                            Text(labels[hour]).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(Color(nsColor: Theme.textTertiary))
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RhythmPair: View {
    let data: ListeningRhythm?
    var body: some View {
        if let data {
            HStack(alignment: .top, spacing: 32) {
                RhythmChart(title: "Day of week", values: data.weekdays,
                            labels: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
                if data.hours.contains(where: { $0 > 0 }) {
                    RhythmChart(title: "Time of day", values: data.hours,
                                labels: (0..<24).map { "\($0 % 12 == 0 ? 12 : $0 % 12) \($0 < 12 ? "AM" : "PM")" })
                }
            }.padding(.vertical, 6)
        }
    }
}

final class HomeRhythmView: NSView {
    private let host = NSHostingView(rootView: RhythmPair(data: nil))
    var archive: TopographyArchive?
    private var data: ListeningRhythm?

    override init(frame: NSRect) {
        super.init(frame: frame)
        host.sizingOptions = []
        host.pin(to: self)
        heightAnchor.constraint(equalToConstant: 158).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ snapshot: DashboardSnapshot, period: ListeningPeriod?) {
        isHidden = snapshot.totalMilliseconds == 0
        let next = ListeningRhythm(snapshot: snapshot, period: period, archive: archive)
        guard next != data else { return }
        data = next
        host.rootView = RhythmPair(data: next)
    }
}
