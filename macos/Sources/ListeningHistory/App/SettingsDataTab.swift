import AppKit
import SwiftUI


@MainActor
struct DataSettingsSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var artworkCache: ArtworkCacheInspectorModel
    @State private var showClearAllConfirmation = false
    let store: DashboardStore
    let actions: SettingsActions

    var body: some View {
        let snapshotPath = store.sourcePath
        let directoryPath = SettingsDataInspector.dataDirectoryURL(for: snapshotPath)?.path
        let snapshotExists = SettingsDataInspector.snapshotExists(for: snapshotPath)
        let statuses = SettingsDataInspector.siblingStatuses(for: snapshotPath)
        let otherItems = actions.items.filter { $0.id != actions.current?.id }
        let removableItems = actions.items.filter(\.removable)
        let totalBytes = actions.items.reduce(Int64(0)) { $0 + $1.bytes }

        SettingsGlassCard(
            "Open dashboard",
            footer: actions.current?.removable == false
                ? "An unsafe legacy dashboard prevents deletion. You can still reimport."
                : "Reimport creates a fresh snapshot. Your original export stays untouched."
        ) {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 12) {
                    if let current = actions.current {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .center, spacing: 8) {
                                Text(current.date.formatted(date: .long, time: .standard))
                                    .font(.system(size: 13.5, weight: .semibold))
                                SettingsStatusBadge(
                                    text: current.active ? "Current" : "Open saved",
                                    tint: current.active ? Color(nsColor: Theme.raspberryDeep) : Color(nsColor: Theme.textSecondary),
                                    background: current.active ? Color(nsColor: Theme.raspberryTint.withAlphaComponent(0.75)) : Color.white.opacity(0.08)
                                )
                            }
                            Text(ByteCountFormatter.string(fromByteCount: current.bytes, countStyle: .file))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(actions.status)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        Button {
                            actions.reimport()
                        } label: {
                            Label("Reimport", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .settingsGlassButton(.prominent)
                        .accessibilityHint("Reimports from the original export folder to build a fresh snapshot, or asks for a folder if it is missing.")

                        Spacer(minLength: 8)

                        if let current = actions.current {
                            Button {
                                actions.reveal(current)
                            } label: {
                                Label("Show in Folder", systemImage: "folder")
                            }
                            .settingsGlassButton(.neutral)
                        }

                        Button(role: .destructive) {
                            if let current = actions.current { actions.remove(current) }
                        } label: {
                            Label("Delete…", systemImage: "trash")
                        }
                        .settingsGlassButton(.destructive)
                        .disabled(actions.current?.removable != true)
                    }
                }
            }
        }

        SettingsGlassCard(
            "Artwork cache",
            footer: "Covers are stored once in an app-wide cache. Apple CDN covers are only fetched when Fetch missing artwork from Apple is on."
        ) {
            SettingsCardRow {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let stats = artworkCache.stats {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ByteCountFormatter.string(fromByteCount: stats.totalBytes, countStyle: .file))
                                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                            Text("\(stats.totalCount) cached \(stats.totalCount == 1 ? "cover" : "covers")")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    } else if let errorMessage = artworkCache.errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Calculating…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                }
            }

            if let stats = artworkCache.stats {
                ForEach(ArtworkCacheBucket.allCases) { bucket in
                    let count = stats.count(for: bucket)
                    let bytes = ByteCountFormatter.string(fromByteCount: stats.bytes(for: bucket), countStyle: .file)
                    SettingsCardDivider()
                    SettingsCardRow {
                        HStack(spacing: 8) {
                            SettingsStatusBadge(text: bucket.title)
                            Spacer(minLength: 8)
                            Text("\(count)")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(bytes)
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(bucket.title), \(count) \(count == 1 ? "cover" : "covers"), \(bytes)")
                    }
                }
            }

            if let errorMessage = artworkCache.errorMessage, artworkCache.stats != nil {
                SettingsCardDivider()
                SettingsCardRow {
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: Theme.raspberryDeep))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsCardDivider()

            SettingsCardRow {
                SettingsGlassMenuPicker(
                    title: "Max cache size",
                    options: ArtworkCacheLimit.allCases,
                    selection: Binding(
                        get: { settings.artworkCacheLimit },
                        set: { settings.artworkCacheLimit = $0 }
                    ),
                    label: \.title,
                    accessibilityHint: "Limits disk space used by downloaded Apple CDN covers. Oldest covers are evicted first."
                )
            }

            SettingsCardDivider()

            SettingsCardRow {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            actions.inspectArtworkCache()
                        } label: {
                            Label("Inspect Cache…", systemImage: "photo.on.rectangle.angled")
                        }
                        .settingsGlassButton(.prominent)
                        .accessibilityLabel("Inspect artwork cache")

                        Button {
                            actions.prefetchTopCovers()
                        } label: {
                            Label("Prefetch Top Covers", systemImage: "arrow.down.circle")
                        }
                        .settingsGlassButton(.neutral)
                        .accessibilityLabel("Prefetch top covers")

                        Spacer(minLength: 8)
                    }

                    HStack(spacing: 8) {
                        Button {
                            Task { @MainActor in
                                await artworkCache.clearRemoteCache()
                            }
                        } label: {
                            Label("Clear Remote Cache", systemImage: "trash")
                        }
                        .settingsGlassButton(.neutral)
                        .accessibilityLabel("Clear remote artwork cache")

                        Button(role: .destructive) {
                            showClearAllConfirmation = true
                        } label: {
                            Label("Clear All…", systemImage: "trash.fill")
                        }
                        .settingsGlassButton(.destructive)
                        .accessibilityLabel("Clear all artwork cache")

                        Spacer(minLength: 8)
                    }

                    if let prefetchMessage = artworkCache.prefetchMessage {
                        Text(prefetchMessage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(prefetchMessage)
                    }
                }
            }
        }
        .task {
            if artworkCache.stats == nil {
                await artworkCache.refresh()
            }
        }
        .alert("Clear all cached artwork?", isPresented: $showClearAllConfirmation) {
            Button("Clear All", role: .destructive) {
                Task { @MainActor in
                    await artworkCache.clearAllCache()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Cached covers from Music.app, Apple CDN, and playlists will be removed. Your listening history and snapshots are not affected.")
        }

        if !actions.items.isEmpty {
            SettingsGlassCard(otherItems.isEmpty ? "Manage snapshots" : "Other managed imports") {
                ForEach(otherItems) { item in
                    let title = item.date.formatted(date: .abbreviated, time: .standard)
                    SettingsCardRow {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(title)
                                        .font(.system(size: 13, weight: .medium))
                                    if item.active {
                                        SettingsStatusBadge(
                                            text: "Active",
                                            tint: Color(nsColor: Theme.raspberryDeep),
                                            background: Color(nsColor: Theme.raspberryTint.withAlphaComponent(0.75))
                                        )
                                    }
                                }
                                Text("\(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file)) · \(item.id.uuidString.prefix(8))")
                                    .foregroundStyle(.secondary)
                                    .font(.system(size: 11.5).monospacedDigit())
                            }
                            Spacer(minLength: 8)
                            Button {
                                actions.reveal(item)
                            } label: {
                                Label("Show in Folder", systemImage: "folder")
                            }
                            .settingsGlassButton(.neutral, compact: true)
                            .accessibilityLabel("Show snapshot from \(title) in folder")

                            Button(role: .destructive) {
                                actions.remove(item)
                            } label: {
                                Text("Delete…")
                            }
                            .settingsGlassButton(.destructive, compact: true)
                            .disabled(!item.removable)
                            .accessibilityLabel("Delete snapshot from \(title)")
                        }
                    }
                    SettingsCardDivider()
                }

                SettingsCardRow {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(actions.items.count) managed \(actions.items.count == 1 ? "snapshot" : "snapshots")")
                                .font(.system(size: 12.5, weight: .medium))
                            Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file) + " total")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button(role: .destructive) {
                            actions.removeAll()
                        } label: {
                            Label("Delete All…", systemImage: "trash")
                        }
                        .settingsGlassButton(.destructive, compact: true)
                        .disabled(removableItems.isEmpty)
                        .accessibilityLabel("Delete all snapshots")
                    }
                }
            }
        }

        SettingsGlassCard(
            "Listening database",
            footer: SettingsWindowController.snapshotFooterText
        ) {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsPathRow(
                        title: "Database file",
                        value: snapshotPath ?? "No database path was supplied."
                    )
                    HStack(spacing: 8) {
                        Button {
                            actions.revealSnapshot()
                        } label: {
                            Label("Show in Folder", systemImage: "folder")
                        }
                        .settingsGlassButton(.neutral, compact: true)
                        .disabled(!snapshotExists)
                        .accessibilityLabel("Show database in folder")

                        Button {
                            actions.copySnapshotPath()
                        } label: {
                            Label("Copy Path", systemImage: "doc.on.doc")
                        }
                        .settingsGlassButton(.neutral, compact: true)
                        .disabled(snapshotPath == nil)
                        .accessibilityLabel("Copy database path")
                    }
                }
            }

            SettingsCardDivider()

            SettingsCardRow {
                SettingsPathRow(
                    title: "Data directory",
                    value: directoryPath ?? "Unavailable"
                )
            }
        }

        SettingsGlassCard(
            "Optional sibling files",
            footer: "Availability only. Report contents are never displayed here."
        ) {
            ForEach(Array(statuses.enumerated()), id: \.element.id) { index, status in
                if index > 0 {
                    SettingsCardDivider()
                }
                SettingsCardRow {
                    HStack(spacing: 8) {
                        Image(systemName: status.isAvailable ? "checkmark.circle.fill" : "minus.circle")
                            .foregroundStyle(status.isAvailable ? Color(nsColor: Theme.successText) : Color.secondary)
                            .accessibilityHidden(true)
                        Text(status.fileName)
                            .font(.system(size: 12.5, design: .monospaced))
                        Spacer(minLength: 12)
                        SettingsStatusBadge(
                            text: status.isAvailable ? "Available" : "Not found",
                            tint: status.isAvailable ? Color(nsColor: Theme.successText) : Color(nsColor: Theme.textTertiary),
                            background: status.isAvailable ? Color(nsColor: Theme.successFill.withAlphaComponent(0.8)) : Color.white.opacity(0.06)
                        )
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(status.fileName), \(status.isAvailable ? "available" : "not found")")
                }
            }
        }
    }
}

struct SettingsPathRow: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value)")
    }
}
