import AppKit

// MARK: - Palette & type for the Listening Eras record

/// Design tokens for the Listening Eras page: one sheet of graphite, paper ink,
/// a single iris accent, and amber reserved for sparse or low-confidence marks.
enum EraPalette {
    static let night = NSColor(hex: 0x121216)
    static let sheet = NSColor(hex: 0x1A1A20)
    static let paper = NSColor(hex: 0xF2F0EA)
    static let ash = NSColor(hex: 0xABA8B7)
    static let ashDim = NSColor(hex: 0x83808F)
    static let hairline = NSColor(hex: 0x2B2A34)
    static let hairlineSoft = NSColor(hex: 0x23222B)

    static let iris = NSColor(hex: 0xA797FF)
    static let irisFill = NSColor(hex: 0x6A54E6)
    static let irisFillHover = NSColor(hex: 0x7B67F2)
    static let irisQuiet = NSColor(hex: 0x262532)
    static let irisQuietHover = NSColor(hex: 0x34314A)
    static let irisLine = NSColor(hex: 0x4A3F78)

    static let amber = NSColor(hex: 0xF0B37A)
    static let mint = NSColor(hex: 0x86D4AE)
    static let coral = NSColor(hex: 0xE98C7B)
    static let teal = NSColor(hex: 0x58BDB6)

    static let meterTrack = NSColor(hex: 0x302F3A)
    static let meterZero = NSColor(hex: 0x4B4958)
    static let gapDash = NSColor(hex: 0x4B4958)

    static func confidenceStripe(for confidence: String?) -> NSColor {
        switch confidence?.lowercased() {
        case "high": return iris
        case "medium": return ashDim
        case "low": return amber
        default: return ashDim
        }
    }

    static func confidenceInk(for confidence: String?) -> NSColor {
        switch confidence?.lowercased() {
        case "high": return iris
        case "medium": return paper
        case "low": return amber
        default: return ash
        }
    }
}

enum EraType {
    /// Editorial display face (New York) for the masthead and era title.
    static func display(_ size: CGFloat, _ weight: NSFont.Weight = .semibold) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.serif),
           let font = NSFont(descriptor: descriptor, size: size) {
            return font
        }
        return base
    }

    static func text(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    /// Monospaced digits only — for aligned numeric values, never tiny labels.
    static func figures(_ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }
}

@MainActor
func eraRule(color: NSColor = EraPalette.hairline) -> HairlineView {
    let line = HairlineView(axis: .horizontal, color: color)
    line.translatesAutoresizingMaskIntoConstraints = false
    return line
}

@MainActor
func eraLabel(_ text: String = "", font: NSFont, color: NSColor, lines: Int = 1,
              breakMode: NSLineBreakMode = .byTruncatingTail) -> NSTextField {
    let label = lines == 1 ? NSTextField(labelWithString: text) : NSTextField(wrappingLabelWithString: text)
    label.font = font
    label.textColor = color
    label.maximumNumberOfLines = lines
    label.lineBreakMode = breakMode
    label.isSelectable = false
    label.isEditable = false
    label.isBordered = false
    label.drawsBackground = false
    label.translatesAutoresizingMaskIntoConstraints = false
    if lines != 1 {
        // Unlimited paragraphs (lines == 0) wrap to the offered column as well.
        label.setContentCompressionResistancePriority(.init(49), for: .horizontal)
    }
    return label
}

// MARK: - Plain-language copy helpers

enum ListeningErasPresentation {
    static func groupedInteger(_ value: Int) -> String {
        FormatSupport.groupedInteger(value)
    }

    static func percent(_ value: Double) -> String {
        String(format: "%.1f%%", value * 100)
    }

    static func decimal(_ value: Double, places: Int = 2) -> String {
        String(format: "%.\(places)f", value)
    }

    static func signedPoints(_ value: Double, places: Int = 2) -> String {
        String(format: "%+.\(places)f pp", value)
    }

    /// Signed number with one decimal, used inside sentences that already carry the unit.
    static func signedNumber(_ value: Double, places: Int = 1) -> String {
        String(format: "%+.\(places)f", value)
    }

    static func intervalRange(_ interval: ListeningErasReport.DisplayInterval) -> String {
        if interval.isPercent {
            return "\(percent(interval.low))–\(percent(interval.high))"
        }
        return "\(decimal(interval.low, places: interval.places))–\(decimal(interval.high, places: interval.places))"
    }

    static func weekCount(_ weeks: Int) -> String {
        "\(weeks) \(weeks == 1 ? "week" : "weeks")"
    }

    static func dayCount(_ days: Int) -> String {
        "\(days) \(days == 1 ? "day" : "days")"
    }

    static func supportedWeeksText(_ era: ListeningErasReport.Era) -> String {
        guard let weeks = era.supportedWeeks else { return "Not reported" }
        if let calendarWeeks = era.calendarWeeks {
            return "\(weeks) of \(calendarWeeks)"
        }
        return "\(weeks)"
    }

    static func expectedWeeksText(_ era: ListeningErasReport.Era) -> String {
        if let weeks = era.supportedWeeks, let calendarWeeks = era.calendarWeeks {
            return "\(weeks) of \(calendarWeeks) weeks"
        }
        return "Supported weeks"
    }

    static func summary(for era: ListeningErasReport.Era) -> String {
        var parts: [String] = []
        if let weeks = era.supportedWeeks { parts.append("\(weekCount(weeks)) supported") }
        if let duration = era.durationMs {
            parts.append("\(FormatSupport.formatDuration(milliseconds: duration)) recorded")
        }
        if let plays = era.plays { parts.append("\(groupedInteger(plays)) plays") }
        return parts.isEmpty ? "Summary not reported in this file." : parts.joined(separator: ", ")
    }

    static func attribution(for era: ListeningErasReport.Era) -> String {
        var parts: [String] = []
        if let artist = era.topArtist {
            parts.append("Top known artist: \(artist.name) (\(percent(artist.fraction)) of exposure)")
        }
        if let genre = era.topGenre {
            parts.append("Top known genre: \(genre.name) (\(percent(genre.fraction)) of exposure)")
        }
        if let unknown = era.unknownArtistShare {
            parts.append("Unknown artist share: \(percent(unknown))")
        }
        if let unknown = era.unknownGenreShare {
            parts.append("Unknown genre share: \(percent(unknown))")
        }
        if let effective = era.effectiveArtists {
            parts.append("Effective known artists: \(decimal(effective, places: 1))")
        }
        if let hhi = era.artistHHI {
            parts.append("Artist HHI (known): \(decimal(hhi, places: 3))")
        }
        return parts.isEmpty
            ? "Attribution and concentration details are not included in this report."
            : parts.joined(separator: "\n")
    }

    static func uncertainty(for era: ListeningErasReport.Era) -> String {
        var lines: [String] = []
        if !era.confidenceReasons.isEmpty {
            lines.append("Confidence basis: " + era.confidenceReasons.joined(separator: ", "))
        }
        let intervals = ListeningErasReport.orderedIntervals(for: era).map {
            "\($0.label) \(intervalRange($0))"
        }
        if !intervals.isEmpty {
            lines.append("95% week-block bootstrap intervals: " + intervals.joined(separator: "; "))
        }
        if lines.isEmpty {
            lines.append("No confidence basis or bootstrap intervals reported in this file.")
        }
        return lines.joined(separator: "\n")
    }

    static func boundary(for era: ListeningErasReport.Era) -> String {
        if !era.isDetailed {
            return "Boundary evidence requires the full eras.json report."
        }
        if era.isFirstInBlock {
            return "First era in its coverage block; the block edge is a coverage edge, not a detected break."
        }
        guard let boundary = era.boundary else {
            return "Boundary evidence not reported for this era."
        }
        var parts: [String] = []
        if let artist = boundary.hellingerArtist {
            parts.append("Hellinger artist \(decimal(artist, places: 4))")
        }
        if let genre = boundary.hellingerGenre {
            parts.append("Hellinger genre \(decimal(genre, places: 4))")
        }
        if let exact = boundary.recoveryExact {
            parts.append("exact bootstrap recovery \(percent(exact))")
        }
        if let near = boundary.recoveryNear {
            parts.append("within 1 week \(percent(near))")
        }
        return parts.isEmpty
            ? "Boundary evidence not reported for this era."
            : parts.joined(separator: ", ")
    }

    static func drivers(_ family: ListeningErasReport.DriverFamily?, category: String) -> String {
        guard let family else {
            return "\(category) drivers not reported in this file."
        }
        var lines: [String] = []
        for (label, rows) in [("Rising", family.rising), ("Falling", family.falling)] {
            for row in rows {
                var details: [String] = [signedPoints(row.deltaPP)]
                if let low = row.lowPP, let high = row.highPP {
                    details.append("95% CI \(signedPoints(low)) to \(signedPoints(high))")
                }
                if let q = row.qValue {
                    details.append("q=\(decimal(q, places: 3))")
                }
                if let previous = row.previousPlays, let current = row.currentPlays {
                    details.append("plays \(previous) → \(current)")
                }
                if let consistent = row.chronologicalSignConsistent {
                    details.append("chronological sign check \(consistent ? "consistent" : "inconsistent")")
                }
                lines.append("\(label): \(row.name) \(details.joined(separator: ", "))")
            }
        }
        if lines.isEmpty {
            lines.append("No \(category.lowercased()) changes above the materiality threshold reported.")
        }
        if let unknown = family.unknownShareDeltaPP {
            lines.append("Unknown share change: \(signedPoints(unknown))")
        }
        if let tested = family.candidatesTested, let significant = family.significantCount {
            lines.append("Candidates tested: \(tested), q ≤ 0.1: \(significant)")
        }
        return lines.joined(separator: "\n")
    }

    static func tracks(for era: ListeningErasReport.Era) -> String {
        if !era.isDetailed {
            return "Representative tracks require the full eras.json report."
        }
        guard !era.tracks.isEmpty else {
            return "No safely artist-linked representative tracks reported for this era."
        }
        return era.tracks.map { track in
            var details: [String] = []
            if let artist = track.linkedArtist { details.append(artist) }
            if let plays = track.plays { details.append("\(plays) plays") }
            if let duration = track.durationMs {
                details.append(FormatSupport.formatDuration(milliseconds: duration))
            }
            return details.isEmpty
                ? track.reference
                : "\(track.reference) (\(details.joined(separator: ", ")))"
        }.joined(separator: "\n")
    }

    static func coverage(report: ListeningErasReport) -> String {
        guard !report.eras.isEmpty else { return "" }
        var lines: [String] = []
        if report.gaps.isEmpty {
            lines.append("No gaps fall between modeled eras.")
        } else {
            let descriptions = report.gaps.map { "\($0.span) (\(dayCount($0.dayCount)) unobserved)" }
            lines.append("Coverage gaps: " + descriptions.joined(separator: "; "))
        }
        if !report.suppressedBlocks.isEmpty {
            let blocks = report.suppressedBlocks.map { block -> String in
                var detail = block.span
                if let weeks = block.supportedWeeks { detail += ", \(weekCount(weeks))" }
                if let plays = block.plays { detail += ", \(plays) plays" }
                if let duration = block.durationMs {
                    detail += ", \(FormatSupport.formatDuration(milliseconds: duration))"
                }
                return detail
            }
            lines.append("Suppressed sparse blocks (not modeled, not bridged): " + blocks.joined(separator: "; "))
        }
        if let observed = report.observedWeeks, let supported = report.supportedWeeks {
            lines.append("Coverage: \(supported) supported of \(observed) observed weeks.")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Human sentences for the page

    static func mappedConfidenceReason(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "support=yes":
            return "there was enough supported listening in the weeks behind it"
        case "support=no":
            return "some weeks had too little supported listening"
        case "boundary_stability=yes":
            return "the boundary held steady when the weeks were resampled"
        case "boundary_stability=no":
            return "the boundary moved when the weeks were resampled"
        default:
            if trimmed.lowercased().hasPrefix("sample_size=") {
                let value = trimmed.split(separator: "=", maxSplits: 1).last.map(String.init) ?? ""
                return value.isEmpty ? nil : "the sample size was \(value)"
            }
            if trimmed.lowercased().hasPrefix("min_segment_weeks=") {
                let value = trimmed.split(separator: "=", maxSplits: 1).last.map(String.init) ?? ""
                return value.isEmpty ? nil : "a segment needs at least \(value) weeks"
            }
            return nil
        }
    }

    static func confidenceSentence(for era: ListeningErasReport.Era) -> String {
        let title = era.confidence?.isEmpty == false
            ? "\(era.confidence!.capitalized) confidence"
            : "Confidence wasn't reported"
        let mapped = era.confidenceReasons.compactMap(mappedConfidenceReason)
        guard !mapped.isEmpty else {
            return "\(title). No reasons were listed in this report."
        }
        let list: String
        if mapped.count == 1 {
            list = mapped[0]
        } else if mapped.count == 2 {
            list = "\(mapped[0]) and \(mapped[1])"
        } else {
            list = mapped.dropLast().joined(separator: ", ") + ", and " + mapped[mapped.count - 1]
        }
        return "\(title), because \(list)."
    }

    static func boundarySentence(for era: ListeningErasReport.Era, previousTitle: String?) -> String {
        if !era.isDetailed {
            return "This compact report has no boundary evidence. Run the full eras analysis to see why the break sits here."
        }
        if era.isFirstInBlock {
            return "This is the first era in its coverage block, so the edge is where coverage begins, not a detected break."
        }
        guard let boundary = era.boundary else {
            return "Boundary evidence wasn't reported for this era."
        }
        let previous = previousTitle ?? "the previous era"
        var sentences: [String] = []
        var recoveryParts: [String] = []
        if let exact = boundary.recoveryExact {
            recoveryParts.append("in this exact week \(percent(exact)) of the time")
        }
        if let near = boundary.recoveryNear {
            recoveryParts.append(recoveryParts.isEmpty
                ? "within one week \(percent(near)) of the time"
                : "and within one week \(percent(near)) of the time")
        }
        if !recoveryParts.isEmpty {
            sentences.append("When weeks were resampled, the break from \(previous) landed \(recoveryParts.joined(separator: " ")).")
        }
        var distanceParts: [String] = []
        if let artist = boundary.hellingerArtist {
            distanceParts.append("artist mix by \(decimal(artist, places: 2))")
        }
        if let genre = boundary.hellingerGenre {
            distanceParts.append("genre mix by \(decimal(genre, places: 2))")
        }
        if !distanceParts.isEmpty {
            sentences.append("Compared with \(previous), the \(distanceParts.joined(separator: " and ")) (0 means identical, 1 means nothing in common).")
        }
        return sentences.isEmpty ? "Boundary evidence wasn't reported for this era." : sentences.joined(separator: " ")
    }

    static func driverCountSentence(_ family: ListeningErasReport.DriverFamily, category: String) -> String {
        let rising = family.rising.count
        let falling = family.falling.count
        if rising == 0 && falling == 0 { return "None cleared the threshold." }
        var parts: [String] = []
        if rising > 0 { parts.append("\(rising) rose") }
        if falling > 0 { parts.append("\(falling) fell") }
        var sentence = parts.joined(separator: ", ")
        if let tested = family.candidatesTested, let significant = family.significantCount {
            sentence += " of \(tested) tested (\(significant) at q ≤ 0.1)"
        }
        return sentence + "."
    }

    static func driverFooter(_ family: ListeningErasReport.DriverFamily, category: String) -> String {
        var parts: [String] = []
        if let delta = family.unknownShareDeltaPP {
            let unit = abs(delta) == 1 ? "point" : "points"
            parts.append("Unknown \(category.lowercased()) share moved \(signedNumber(delta)) \(unit).")
        }
        if let minDelta = family.minAbsoluteDeltaPP {
            parts.append("Only shifts of \(decimal(minDelta, places: 1)) points or more were counted.")
        }
        return parts.joined(separator: " ")
    }

    static func coverageSentences(for report: ListeningErasReport) -> [String] {
        guard !report.eras.isEmpty else { return [] }
        var sentences: [String] = []
        if let observed = report.observedWeeks, let supported = report.supportedWeeks {
            let unsupported = report.unsupportedWeeks ?? max(0, observed - supported)
            if observed == 0 {
                sentences.append("No weeks were observed.")
            } else if unsupported == 0 {
                sentences.append("Listening was supported in all \(observed) observed weeks.")
            } else {
                sentences.append("Listening was supported in \(supported) of \(observed) observed weeks; \(unsupported) had too little to model.")
            }
        }
        if report.gaps.isEmpty {
            sentences.append("No gaps fall between modeled eras.")
        } else if report.gaps.count == 1, let gap = report.gaps.first {
            sentences.append("One gap of \(dayCount(gap.dayCount)) sits between modeled eras (\(gap.span)).")
        } else {
            let list = report.gaps.map { "\($0.span) (\(dayCount($0.dayCount)))" }.joined(separator: "; ")
            sentences.append("\(report.gaps.count) gaps sit between modeled eras: \(list).")
        }
        if report.suppressedBlocks.count == 1, let block = report.suppressedBlocks.first {
            var details: [String] = []
            if let weeks = block.supportedWeeks { details.append(weekCount(weeks)) }
            if let plays = block.plays { details.append("\(plays) \(plays == 1 ? "play" : "plays")") }
            if let duration = block.durationMs {
                details.append(FormatSupport.formatDuration(milliseconds: duration))
            }
            let parenthetical = details.isEmpty ? block.span : "\(block.span); \(details.joined(separator: ", "))"
            sentences.append("One sparse block (\(parenthetical)) was left out: it wasn't modeled and wasn't bridged.")
        } else if report.suppressedBlocks.count > 1 {
            let spans = report.suppressedBlocks.map(\.span).joined(separator: "; ")
            sentences.append("\(report.suppressedBlocks.count) sparse blocks were left out, neither modeled nor bridged: \(spans).")
        }
        return sentences
    }

    static func technicalBoundaryNote(for era: ListeningErasReport.Era) -> String {
        guard era.isDetailed else { return "" }
        var parts: [String] = []
        if !era.confidenceReasons.isEmpty {
            parts.append("confidence basis \(era.confidenceReasons.joined(separator: ", "))")
        }
        if let boundary = era.boundary {
            if let exact = boundary.recoveryExact {
                parts.append("bootstrap exact \(decimal(exact, places: 2))")
            }
            if let near = boundary.recoveryNear {
                parts.append("within one week \(decimal(near, places: 2))")
            }
            if let artist = boundary.hellingerArtist {
                parts.append("Hellinger artist \(decimal(artist, places: 4))")
            }
            if let genre = boundary.hellingerGenre {
                parts.append("Hellinger genre \(decimal(genre, places: 4))")
            }
        }
        return parts.isEmpty ? "" : "Technical notes: " + parts.joined(separator: "; ") + "."
    }

    static func mixNotes(for era: ListeningErasReport.Era) -> String {
        var parts: [String] = []
        if let effective = era.effectiveArtists {
            parts.append("effective known artists \(decimal(effective, places: 1))")
        }
        if let hhi = era.artistHHI {
            parts.append("artist concentration \(decimal(hhi, places: 2)) on the HHI scale, where higher means fewer artists dominate")
        }
        if let top1 = era.topOneArtistShare, era.topArtist == nil || abs(top1 - (era.topArtist?.fraction ?? -1)) > 0.0005 {
            parts.append("top known artist share \(percent(top1))")
        }
        guard !parts.isEmpty else { return "" }
        let body = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + ", and " + parts[parts.count - 1]
        return body.prefix(1).uppercased() + body.dropFirst() + "."
    }

    static func keyboardHint(hasEras: Bool) -> String {
        hasEras
            ? "Use the left and right arrow keys to step through eras. Home and End jump to the first and last."
            : ""
    }

    static let exploratoryNote = "Eras are an exploratory reading of where the artist mix shifted. They describe what was recorded, not why you listened."
}
