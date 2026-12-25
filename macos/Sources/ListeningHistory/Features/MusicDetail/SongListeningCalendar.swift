import AppKit

@MainActor
final class SongListeningCalendar: NSView {
    let disclosure = NSButton()
    private(set) var selectedKey: String?
    private let dailyTime: [String: Int64]
    private let months: [CivilDate]
    private var position: Int
    private let alwaysExpanded: Bool
    private let hidesSingleMonthHeader: Bool
    var visibleMonth: CivilDate? { months.indices.contains(position) ? months[position] : nil }

    private let stack = NSStackView()
    private let summary = NSTextField(labelWithString: "")
    private let monthTitle = NSTextField(labelWithString: "")
    private let previous = HomeLinkButton(title: "", target: nil, action: nil)
    private let next = HomeLinkButton(title: "", target: nil, action: nil)
    private var buttons: [String: NSButton] = [:]
    private var height: CGFloat = 24

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    init(dailyTime: [String: Int64], alwaysExpanded: Bool = false, hidesSingleMonthHeader: Bool = false) {
        self.dailyTime = dailyTime.filter { CivilDate.parseISO($0.key) != nil }
        self.alwaysExpanded = alwaysExpanded
        self.hidesSingleMonthHeader = hidesSingleMonthHeader
        months = Set(self.dailyTime.keys.compactMap(CivilDate.parseISO).map {
            CivilDate(year: $0.year, month: $0.month, day: 1)
        }).sorted { $0.dayNumber < $1.dayNumber }
        position = months.count - 1
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.group)
        setAccessibilityLabel("Listening calendar")

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.pin(to: self)

        let count = self.dailyTime.count
        let countText = "\(count) \(count == 1 ? "day" : "days")"
        if alwaysExpanded {
            let headingLabel = NSTextField(labelWithString: "Listening calendar")
            headingLabel.font = FontSupport.system(size: 14.5, weight: .semibold)
            headingLabel.textColor = Theme.textPrimary
            headingLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let countLabel = NSTextField(labelWithString: countText)
            countLabel.font = FontSupport.monospacedDigit(size: 11.5, weight: .medium)
            countLabel.textColor = Theme.textTertiary
            countLabel.setContentHuggingPriority(.required, for: .horizontal)

            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            let heading = NSStackView(views: [headingLabel, spacer, countLabel])
            heading.orientation = .horizontal
            heading.alignment = .firstBaseline
            heading.heightAnchor.constraint(equalToConstant: 24).isActive = true
            stack.addArrangedSubview(heading)
            heading.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            disclosure.state = count > 0 ? .on : .off
            disclosure.isEnabled = count > 0
            disclosure.isHidden = true
        } else {
            let title = "Listening days · \(countText)"
            disclosure.setButtonType(.pushOnPushOff)
            disclosure.bezelStyle = .disclosure
            disclosure.title = ""
            disclosure.isEnabled = count > 0
            disclosure.setAccessibilityLabel(title)
            disclosure.target = self
            disclosure.action = #selector(toggle)
            let label = HomeLinkButton(title: title, target: disclosure, action: #selector(NSButton.performClick(_:)))
            label.isBordered = false
            label.font = FontSupport.system(size: 14, weight: .semibold)
            label.contentTintColor = Theme.textPrimary
            label.setAccessibilityElement(false)
            let heading = NSStackView(views: [disclosure, label])
            heading.heightAnchor.constraint(equalToConstant: height).isActive = true
            stack.addArrangedSubview(heading)
        }

        for (button, symbol, name) in [(previous, "chevron.left", "Previous listening month"),
                                      (next, "chevron.right", "Next listening month")] {
            button.title = ""
            button.isBordered = false
            button.contentTintColor = Theme.textSecondary
            button.focusRingType = .exterior
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
                .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
            image?.isTemplate = true
            button.image = image
            button.setAccessibilityLabel(name)
            button.target = self
            button.action = #selector(navigate(_:))
        }
        monthTitle.alignment = .center
        monthTitle.font = FontSupport.system(size: 12.5, weight: .semibold)
        monthTitle.textColor = Theme.textPrimary
        summary.font = FontSupport.monospacedDigit(size: 11, weight: .medium)
        summary.textColor = Theme.textSecondary
        summary.lineBreakMode = .byTruncatingTail

        if alwaysExpanded && count > 0 {
            rebuild()
        }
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
        if let previousKey = selectedKey, let previousButton = buttons[previousKey] {
            previousButton.state = .off
            (previousButton as? CalendarDayButton)?.isSelectedDay = false
        }
        selectedKey = key
        button.state = .on
        (button as? CalendarDayButton)?.isSelectedDay = true
        summary.stringValue = "\(date.tooltipLabel) · \(FormatSupport.formatDuration(milliseconds: ms))"
        NSAccessibility.post(element: summary, notification: .valueChanged)
    }

    private func addRow(_ view: NSView, height rowHeight: CGFloat) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        view.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true
        height += rowHeight + stack.spacing
    }

    private func makeLegendItem(color: NSColor, label: String) -> NSView {
        let swatch = NSView()
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 3
        swatch.layer?.cornerCurve = .continuous
        swatch.layer?.backgroundColor = resolvedCGColor(color)
        swatch.translatesAutoresizingMaskIntoConstraints = false
        swatch.widthAnchor.constraint(equalToConstant: 8).isActive = true
        swatch.heightAnchor.constraint(equalToConstant: 8).isActive = true

        let text = NSTextField(labelWithString: label)
        text.font = FontSupport.system(size: 10.5, weight: .regular)
        text.textColor = Theme.textTertiary

        let row = NSStackView(views: [swatch, text])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        return row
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
        previous.contentTintColor = previous.isEnabled ? Theme.textSecondary : Theme.textTertiary.withAlphaComponent(0.35)
        next.isEnabled = position + 1 < months.count
        next.contentTintColor = next.isEnabled ? Theme.textSecondary : Theme.textTertiary.withAlphaComponent(0.35)
        monthTitle.stringValue = "\(CivilDate.monthNames[month.month - 1]) \(month.year)"
        if !(hidesSingleMonthHeader && months.count == 1) {
            let navigation = NSStackView(views: [previous, monthTitle, next])
            navigation.orientation = .horizontal
            navigation.alignment = .centerY
            navigation.distribution = .fill
            monthTitle.setContentHuggingPriority(.defaultLow, for: .horizontal)
            addRow(navigation, height: 24)
        }

        let weekdayHeaders = ["M", "T", "W", "T", "F", "S", "S"]
        let weekdays = NSStackView(views: weekdayHeaders.map { letter in
            let label = NSTextField(labelWithString: letter)
            label.alignment = .center
            label.font = FontSupport.system(size: 10, weight: .semibold)
            label.textColor = Theme.textTertiary
            return label
        })
        weekdays.orientation = .horizontal
        weekdays.distribution = .fillEqually
        weekdays.spacing = 3
        addRow(weekdays, height: 16)

        let maxMs = max(Int64(1), dailyTime.values.max() ?? 1)
        // CivilDate counts weekdays from Thursday. Keep dates independent of UTC offsets.
        var start = month.dayNumber - (month.weekdayIndex + 3) % 7
        repeat {
            let week = NSStackView()
            week.orientation = .horizontal
            week.distribution = .fillEqually
            week.spacing = 3
            for offset in 0..<7 {
                let date = CivilDate.fromDayNumber(start + offset)
                guard date.month == month.month else {
                    week.addArrangedSubview(NSView())
                    continue
                }
                let key = date.isoString
                let ms = dailyTime[key]
                let intensity: CGFloat? = ms.map {
                    let ratio = Double($0) / Double(maxMs)
                    return CGFloat(max(0.38, min(1.0, pow(ratio, 0.58))))
                }
                let button = CalendarDayButton(
                    day: date.day,
                    intensity: intensity,
                    target: self,
                    action: #selector(choose(_:))
                )
                button.identifier = NSUserInterfaceItemIdentifier(key)
                if let ms {
                    buttons[key] = button
                    button.setAccessibilityLabel("\(date.tooltipLabel), \(FormatSupport.formatDuration(milliseconds: ms)), matched by title and artist")
                } else {
                    button.isEnabled = false
                    button.setAccessibilityLabel("\(date.tooltipLabel), no matching data")
                }
                week.addArrangedSubview(button)
                button.heightAnchor.constraint(equalTo: week.heightAnchor).isActive = true
            }
            addRow(week, height: 28)
            start += 7
        } while CivilDate.fromDayNumber(start).month == month.month

        summary.stringValue = "Select an active day"
        summary.textColor = Theme.textTertiary
        addRow(summary, height: 16)

        let legend = NSStackView(views: [
            makeLegendItem(color: Theme.raspberry, label: "Active"),
            makeLegendItem(color: Theme.surfaceSubtle.withAlphaComponent(0.55), label: "No matching data")
        ])
        legend.orientation = .horizontal
        legend.alignment = .centerY
        legend.spacing = 12
        addRow(legend, height: 16)

        if let selectedKey { selectDay(selectedKey) }
    }
}

private final class CalendarDayButton: NSButton {
    private let dayNumber: Int
    private let intensity: CGFloat?
    private let label = NSTextField(labelWithString: "")
    var isSelectedDay = false {
        didSet {
            if oldValue != isSelectedDay { applyStyle() }
        }
    }

    init(day: Int, intensity: CGFloat?, target: AnyObject?, action: Selector?) {
        self.dayNumber = day
        self.intensity = intensity
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        isBordered = false
        title = ""
        focusRingType = .exterior
        setButtonType(.momentaryChange)
        self.target = target
        self.action = action

        label.stringValue = String(day)
        label.alignment = .center
        label.font = FontSupport.monospacedDigit(size: 11, weight: intensity != nil ? .semibold : .regular)
        label.textColor = intensity != nil ? Theme.textPrimary : Theme.textTertiary.withAlphaComponent(0.65)
        label.isBezeled = false
        label.drawsBackground = false
        label.isEditable = false
        label.isSelectable = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        applyStyle()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 28)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
    }

    override func resetCursorRects() {
        if intensity != nil && isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    private static func srgbColor(_ color: NSColor) -> NSColor {
        color.usingColorSpace(.sRGB) ?? color
    }

    private func applyStyle() {
        guard let layer else { return }
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        if let intensity {
            let base = Self.srgbColor(Theme.raspberryBorder)
            let hot = Self.srgbColor(Theme.raspberry)
            let peak = Self.srgbColor(Theme.raspberrySoft)
            let fill: NSColor
            if intensity < 0.72 {
                let t = max(0, min(1, (intensity - 0.38) / 0.34))
                fill = base.blended(withFraction: t, of: hot) ?? hot
            } else {
                let t = max(0, min(1, (intensity - 0.72) / 0.28))
                fill = hot.blended(withFraction: t, of: peak) ?? hot
            }
            layer.backgroundColor = resolvedCGColor(fill)
            if isSelectedDay {
                layer.borderColor = resolvedCGColor(Theme.textPrimary)
                layer.borderWidth = 1.6
            } else {
                layer.borderColor = nil
                layer.borderWidth = 0
            }
        } else {
            layer.backgroundColor = resolvedCGColor(Theme.surfaceSubtle.withAlphaComponent(0.32))
            layer.borderColor = nil
            layer.borderWidth = 0
        }
    }
}
