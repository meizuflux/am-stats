import AppKit

@MainActor
final class SongListeningCalendar: NSView {
    let disclosure = NSButton()
    private(set) var selectedKey: String?
    private let dailyTime: [String: Int64]
    private let months: [CivilDate]
    private var position: Int
    var visibleMonth: CivilDate? { months.indices.contains(position) ? months[position] : nil }

    private let stack = NSStackView()
    private let summary = NSTextField(labelWithString: "")
    private let monthTitle = NSTextField(labelWithString: "")
    private let previous = NSButton()
    private let next = NSButton()
    private var buttons: [String: NSButton] = [:]
    private var height: CGFloat = 24

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    init(dailyTime: [String: Int64]) {
        self.dailyTime = dailyTime.filter { CivilDate.parseISO($0.key) != nil }
        months = Set(self.dailyTime.keys.compactMap(CivilDate.parseISO).map {
            CivilDate(year: $0.year, month: $0.month, day: 1)
        }).sorted { $0.dayNumber < $1.dayNumber }
        position = months.count - 1
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.pin(to: self)
        let count = self.dailyTime.count
        let title = "Listening days · \(count) \(count == 1 ? "day" : "days")"
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.bezelStyle = .disclosure
        disclosure.title = ""
        disclosure.isEnabled = count > 0
        disclosure.setAccessibilityLabel(title)
        disclosure.target = self
        disclosure.action = #selector(toggle)
        let label = NSButton(title: title, target: disclosure, action: #selector(NSButton.performClick(_:)))
        label.isBordered = false
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.setAccessibilityElement(false)
        let heading = NSStackView(views: [disclosure, label])
        heading.heightAnchor.constraint(equalToConstant: height).isActive = true
        stack.addArrangedSubview(heading)
        for (button, symbol, name) in [(previous, "chevron.left", "Previous listening month"),
                                      (next, "chevron.right", "Next listening month")] {
            button.title = ""
            button.widthAnchor.constraint(equalToConstant: 32).isActive = true
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
            button.setAccessibilityLabel(name)
            button.target = self
            button.action = #selector(navigate(_:))
        }
        monthTitle.alignment = .center
        monthTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggle() { rebuild() }
    @objc private func navigate(_ sender: NSButton) { stepMonth(sender === previous ? -1 : 1) }
    @objc private func choose(_ sender: NSButton) {
        if let key = sender.identifier?.rawValue { selectDay(key) }
    }

    func stepMonth(_ step: Int) {
        guard (-1...1).contains(step), step != 0, months.indices.contains(position + step) else { return }
        position += step
        selectedKey = nil
        rebuild()
    }

    func selectDay(_ key: String) {
        guard let button = buttons[key], let date = CivilDate.parseISO(key), let ms = dailyTime[key] else { return }
        if let selectedKey { buttons[selectedKey]?.state = .off }
        selectedKey = key
        button.state = .on
        summary.stringValue = "\(date.tooltipLabel) · \(FormatSupport.formatDuration(milliseconds: ms))"
        NSAccessibility.post(element: summary, notification: .valueChanged)
    }

    private func addRow(_ view: NSView, height rowHeight: CGFloat) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        view.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true
        height += rowHeight + stack.spacing
    }

    private func rebuild() {
        for view in stack.arrangedSubviews.dropFirst() {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        buttons.removeAll()
        height = 24
        defer { invalidateIntrinsicContentSize() }
        guard disclosure.state == .on, let month = visibleMonth else { return }
        previous.isEnabled = position > 0
        next.isEnabled = position + 1 < months.count
        monthTitle.stringValue = "\(CivilDate.monthNames[month.month - 1]) \(month.year)"
        let navigation = NSStackView(views: [previous, monthTitle, next])
        navigation.distribution = .fill
        monthTitle.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addRow(navigation, height: 28)
        let weekdays = NSStackView(views: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].map {
            let label = NSTextField(labelWithString: $0)
            label.alignment = .center
            label.textColor = .secondaryLabelColor
            return label
        })
        weekdays.distribution = .fillEqually
        addRow(weekdays, height: 20)

        // CivilDate counts weekdays from Thursday. Keep dates independent of UTC offsets.
        var start = month.dayNumber - (month.weekdayIndex + 3) % 7
        repeat {
            let week = NSStackView()
            week.distribution = .fillEqually
            for offset in 0..<7 {
                let date = CivilDate.fromDayNumber(start + offset)
                guard date.month == month.month else {
                    week.addArrangedSubview(NSView())
                    continue
                }
                let key = date.isoString
                let button = NSButton(title: String(date.day), target: self, action: #selector(choose(_:)))
                button.identifier = NSUserInterfaceItemIdentifier(key)
                button.setButtonType(.pushOnPushOff)
                button.bezelStyle = .regularSquare
                if let ms = dailyTime[key] {
                    buttons[key] = button
                    button.bezelColor = .controlAccentColor
                    button.font = .systemFont(ofSize: 13, weight: .bold)
                    button.setAccessibilityLabel("\(date.tooltipLabel), \(FormatSupport.formatDuration(milliseconds: ms)), matched by title and artist")
                } else {
                    button.isEnabled = false
                    button.isBordered = false
                    button.setAccessibilityLabel("\(date.tooltipLabel), no matching data")
                }
                week.addArrangedSubview(button)
            }
            addRow(week, height: 28)
            start += 7
        } while CivilDate.fromDayNumber(start).month == month.month
        summary.stringValue = "Select a highlighted day"
        addRow(summary, height: 20)
        let caption = NSTextField(labelWithString: "Matched by title and artist")
        caption.textColor = .secondaryLabelColor
        caption.font = .systemFont(ofSize: 11)
        addRow(caption, height: 18)
        if let selectedKey { selectDay(selectedKey) }
    }
}
