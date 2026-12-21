//
//  CommunicationLogView.swift
//  LibreTransmitterUI
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import SwiftUI
import LoopKit
import LibreTransmitter

/// The recent sensor and transmitter communication, newest first, with identifiers hidden
struct CommunicationLogView: View {
    let log: DeviceCommunicationLog
    /// Read on the main queue each time the log is loaded
    let identifiers: () -> [String]

    @State private var entries: [DeviceCommunicationLogEntry] = []
    /// Newer entries, held back while the user is scrolled down so the list does not move
    @State private var pendingEntries: [DeviceCommunicationLogEntry]?
    @State private var loadedIdentifiers: Set<String> = []
    @State private var redactionCache = LogRedactionCache()
    @State private var loadGeneration = 0
    @State private var isLoaded = false
    @State private var isAtTop = true
    @State private var isLive = true
    @State private var filter: DeviceLogEntryType?
    @State private var searchText = ""
    @State private var expandedIDs: Set<Int> = []
    @State private var copiedCount: Int?
    @State private var copyTrigger = 0
    @State private var isConfirmingClear = false

    private static let types: [DeviceLogEntryType] = [.send, .receive, .connection, .error, .delegate, .delegateResponse]
    private static let topID = "filters"

    private var query: String {
        searchText.trimmingCharacters(in: .whitespaces)
    }

    /// The entries matching the search, of any type
    private var searchedEntries: [DeviceCommunicationLogEntry] {
        let query = query
        guard !query.isEmpty else {
            return entries
        }
        return entries.filter {
            $0.message.localizedCaseInsensitiveContains(query) || $0.type.logName.localizedCaseInsensitiveContains(query)
        }
    }

    private func filtered(_ entries: [DeviceCommunicationLogEntry]) -> [DeviceCommunicationLogEntry] {
        guard let filter else {
            return entries
        }
        return entries.filter { $0.type == filter }
    }

    var body: some View {
        let searchedEntries = searchedEntries
        let visibleEntries = filtered(searchedEntries)
        ScrollViewReader { proxy in
            List {
                if !entries.isEmpty {
                    Section {
                        filterChips(counting: searchedEntries)
                            .id(Self.topID)
                            .onAppear {
                                isAtTop = true
                                showPendingEntries()
                            }
                            .onDisappear { isAtTop = false }
                    }
                }
                if isLoaded && !entries.isEmpty && visibleEntries.isEmpty {
                    noMatches
                }
                ForEach(LogDay.grouping(visibleEntries)) { day in
                    Section(header: Text(day.title)) {
                        ForEach(Array(day.entries.enumerated()), id: \.element.id) { index, entry in
                            // Counted from the day's oldest entry, so a new entry at the top does not swap every stripe
                            CommunicationLogRow(entry: entry, isStriped: !(day.entries.count - 1 - index).isMultiple(of: 2),
                                                isExpanded: expandedIDs.contains(entry.id)) {
                                toggleExpanded(entry.id)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay(alignment: .top) {
                if pendingEntries != nil {
                    Button {
                        showPendingEntries()
                        withAnimation {
                            proxy.scrollTo(Self.topID, anchor: .top)
                        }
                    } label: {
                        Label(LocalizedString("New Messages", comment: "Button that scrolls the communication log up to messages that arrived while it was scrolled down"), systemImage: "arrow.up")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .overlay {
            if !isLoaded {
                ProgressView(LocalizedString("Loading…", comment: "Shown while the communication log loads"))
            } else if entries.isEmpty {
                ContentUnavailableView {
                    Label(LocalizedString("No Messages Yet", comment: "Title of the empty communication log"), systemImage: "antenna.radiowaves.left.and.right.slash")
                } description: {
                    Text(LocalizedString("Messages to and from the sensor and transmitter since Loop started appear here.", comment: "Description of the empty communication log"))
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let copiedCount {
                Text(copiedMessage(count: copiedCount))
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .navigationTitle(LocalizedString("Communication Log", comment: "Title of the communication log screen"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: LocalizedString("Search messages", comment: "Placeholder of the communication log search field"))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    copy(visibleEntries)
                } label: {
                    Label(LocalizedString("Copy", comment: "Button title to copy the communication log"), systemImage: "doc.on.doc")
                }
                .disabled(visibleEntries.isEmpty)
                moreMenu(visibleEntries: visibleEntries)
            }
        }
        .confirmationDialog(LocalizedString("Clear the communication log?", comment: "Title of the confirmation to clear the communication log"),
                            isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button(LocalizedString("Clear Log", comment: "Button title to clear the communication log"), role: .destructive, action: clear)
        } message: {
            Text(LocalizedString("This removes every message in the log. New messages still appear as they arrive.", comment: "Message of the confirmation to clear the communication log"))
        }
        .sensoryFeedback(.success, trigger: copyTrigger)
        .task(id: isLive) {
            await refresh()
            guard isLive else {
                return
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else {
                    return
                }
                await refresh()
            }
        }
        .task(id: copyTrigger) {
            guard copiedCount != nil else {
                return
            }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else {
                return
            }
            withAnimation {
                copiedCount = nil
            }
        }
        .refreshable { await refresh(force: true) }
    }

    private func moreMenu(visibleEntries: [DeviceCommunicationLogEntry]) -> some View {
        Menu {
            ShareLink(item: CommunicationLogText(entries: visibleEntries),
                      preview: SharePreview(LocalizedString("Communication Log", comment: "Title of the communication log screen"))) {
                Label(LocalizedString("Share", comment: "Button title to share the communication log"), systemImage: "square.and.arrow.up")
            }
            .disabled(visibleEntries.isEmpty)
            Toggle(isOn: $isLive) {
                Label(LocalizedString("Live Updates", comment: "Communication log menu toggle that shows new messages as they arrive"), systemImage: "dot.radiowaves.left.and.right")
            }
            Divider()
            Button(role: .destructive) {
                isConfirmingClear = true
            } label: {
                Label(LocalizedString("Clear Log", comment: "Button title to clear the communication log"), systemImage: "trash")
            }
            .disabled(entries.isEmpty)
        } label: {
            Label(LocalizedString("More", comment: "Button title of the communication log menu with more actions"), systemImage: "ellipsis.circle")
        }
    }

    private var noMatches: some View {
        Group {
            if query.isEmpty {
                ContentUnavailableView {
                    Label(LocalizedString("No Matching Messages", comment: "Title of the communication log when no entry matches the filter"), systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text(LocalizedString("No messages of the selected type.", comment: "Description of the communication log when no entry has the selected type"))
                } actions: {
                    clearFiltersButton
                }
            } else {
                VStack {
                    ContentUnavailableView.search(text: query)
                    clearFiltersButton
                }
            }
        }
        .listRowBackground(Color.clear)
    }

    private var clearFiltersButton: some View {
        Button(LocalizedString("Clear Filters", comment: "Button title to show every communication log entry again")) {
            filter = nil
            searchText = ""
        }
        .buttonStyle(.bordered)
    }

    /// All, and each type in the log, with how many entries matching the search it has
    private func filterChips(counting searchedEntries: [DeviceCommunicationLogEntry]) -> some View {
        var counts: [DeviceLogEntryType: Int] = [:]
        for entry in searchedEntries {
            counts[entry.type, default: 0] += 1
        }
        let presentTypes = Set(entries.map(\.type))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                LogFilterChip(title: LocalizedString("All", comment: "Communication log filter chip showing every type"),
                              systemImage: nil, tint: .accentColor, count: searchedEntries.count, isSelected: filter == nil) {
                    filter = nil
                }
                ForEach(Self.types.filter(presentTypes.contains), id: \.self) { type in
                    LogFilterChip(title: type.logName, systemImage: type.logSymbol, tint: type.logTint,
                                  count: counts[type] ?? 0, isSelected: filter == type) {
                        filter = type
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    private func toggleExpanded(_ id: Int) {
        withAnimation(.snappy) {
            if expandedIDs.remove(id) == nil {
                expandedIDs.insert(id)
            }
        }
    }

    /// Loads the log again when it has a newer entry or the identifiers changed, redacting only new entries
    private func refresh(force: Bool = false) async {
        let identifiers = identifiers()
        let rawEntries = log.entries
        let shownNewestID = (pendingEntries ?? entries).first?.id
        guard force || !isLoaded || rawEntries.first?.id != shownNewestID || Set(identifiers) != loadedIdentifiers else {
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        let cache = redactionCache
        let redacted = await Task.detached(priority: .userInitiated) {
            cache.redacted(rawEntries, identifiers: identifiers)
        }.value
        // A clear or a later load while redacting makes this result stale
        guard generation == loadGeneration else {
            return
        }
        loadedIdentifiers = Set(identifiers)
        if isLoaded && !isAtTop && !entries.isEmpty && redacted.first?.id != entries.first?.id {
            withAnimation {
                pendingEntries = redacted
            }
        } else {
            entries = redacted
            pendingEntries = nil
        }
        isLoaded = true
    }

    private func showPendingEntries() {
        guard let pendingEntries else {
            return
        }
        entries = pendingEntries
        withAnimation {
            self.pendingEntries = nil
        }
    }

    private func copy(_ entries: [DeviceCommunicationLogEntry]) {
        UIPasteboard.general.string = CommunicationLogText(entries: entries).text
        withAnimation {
            copiedCount = entries.count
        }
        copyTrigger += 1
        AccessibilityNotification.Announcement(copiedMessage(count: entries.count)).post()
    }

    private func copiedMessage(count: Int) -> String {
        String.localizedStringWithFormat(LocalizedString("Copied %lld entries", comment: "Shown briefly after copying the communication log (1: number of entries)"), count)
    }

    private func clear() {
        log.clear()
        loadGeneration += 1
        entries = []
        pendingEntries = nil
        expandedIDs = []
        filter = nil
        searchText = ""
    }
}

/// Log entries as plain text, one per line, built only when copied or shared
struct CommunicationLogText: Transferable {
    let entries: [DeviceCommunicationLogEntry]

    var text: String {
        entries.map(CommunicationLogRow.line(for:)).joined(separator: "\n")
    }

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation { $0.text }
    }
}

/// The entries of one day, newest first
private struct LogDay: Identifiable {
    let id: Date
    let entries: [DeviceCommunicationLogEntry]

    var title: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(id) {
            return LocalizedString("Today", comment: "Communication log section header for today's entries")
        } else if calendar.isDateInYesterday(id) {
            return LocalizedString("Yesterday", comment: "Communication log section header for yesterday's entries")
        }
        return id.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    /// Entries in order, split at each new day
    static func grouping(_ entries: [DeviceCommunicationLogEntry]) -> [LogDay] {
        let calendar = Calendar.current
        var days: [LogDay] = []
        var current: [DeviceCommunicationLogEntry] = []
        var currentDay: Date?
        for entry in entries {
            let day = calendar.startOfDay(for: entry.date)
            if day != currentDay, let currentDay {
                days.append(LogDay(id: currentDay, entries: current))
                current = []
            }
            currentDay = day
            current.append(entry)
        }
        if let currentDay {
            days.append(LogDay(id: currentDay, entries: current))
        }
        return days
    }
}

/// One log entry: its type, time and message, which a tap expands
struct CommunicationLogRow: View {
    let entry: DeviceCommunicationLogEntry
    /// Every other row is slightly tinted so rows are easy to tell apart
    var isStriped = false
    let isExpanded: Bool
    let toggleExpanded: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isTruncated = false

    private static let collapsedLineLimit = 3

    private static let timeFormat = Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
        timeZone: .autoupdatingCurrent, calendar: .autoupdatingCurrent)

    private static let dateTimeFormat = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
        timeZone: .autoupdatingCurrent, calendar: .autoupdatingCurrent)

    /// The entry as one line of plain text, for copying and sharing
    static func line(for entry: DeviceCommunicationLogEntry) -> String {
        "\(entry.date.formatted(dateTimeFormat)) [\(entry.type.logName)] \(entry.message)"
    }

    var body: some View {
        let headerLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 6))
        VStack(alignment: .leading, spacing: 6) {
            headerLayout {
                LogTypeChip(type: entry.type)
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                }
                HStack(spacing: 4) {
                    Text(entry.date, format: Self.timeFormat)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if isTruncated || isExpanded {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            Text(entry.message)
                .font(.footnote.monospaced())
                .foregroundStyle(.primary)
                .lineLimit(isExpanded ? nil : Self.collapsedLineLimit)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if !isExpanded {
                        truncationReader
                    }
                }
            if isExpanded {
                Label {
                    Text(entry.date, format: .relative(presentation: .named))
                } icon: {
                    Image(systemName: "clock")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggleExpanded)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .listRowBackground(rowBackground)
        .contextMenu {
            Button {
                UIPasteboard.general.string = entry.message
            } label: {
                Label(LocalizedString("Copy Message", comment: "Context menu item to copy one communication log message"), systemImage: "doc.on.doc")
            }
            Button {
                UIPasteboard.general.string = Self.line(for: entry)
            } label: {
                Label(LocalizedString("Copy Entry with Time", comment: "Context menu item to copy one communication log entry with its date and type"), systemImage: "clock")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(isTruncated && !isExpanded
                           ? LocalizedString("Shows the full message", comment: "VoiceOver hint for a shortened communication log entry")
                           : "")
        .accessibilityAction(.default, toggleExpanded)
    }

    /// Whether the full message is taller than the collapsed one
    private var truncationReader: some View {
        ViewThatFits(in: .vertical) {
            Text(entry.message)
                .font(.footnote.monospaced())
                .hidden()
                .onAppear { isTruncated = false }
            Color.clear
                .onAppear { isTruncated = true }
        }
    }

    private var rowBackground: some View {
        Color(.secondarySystemGroupedBackground)
            .overlay(isStriped ? Color(.quaternarySystemFill) : Color.clear)
            .overlay(entry.type == .error ? Color(.systemRed).opacity(0.12) : Color.clear)
    }

    private var accessibilityLabel: String {
        var parts = [entry.type.logName, entry.date.formatted(date: .omitted, time: .standard), entry.message]
        if isExpanded {
            parts.append(entry.date.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: ", ")
    }
}

/// A capsule that shows the entries of one type, or all of them
private struct LogFilterChip: View {
    let title: String
    let systemImage: String?
    let tint: Color
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(tint)
                }
                Text(title)
                Text(count, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isSelected ? tint : .primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isSelected ? AnyShapeStyle(tint.opacity(0.18)) : AnyShapeStyle(Color(.secondarySystemGroupedBackground)),
                        in: Capsule())
            .overlay {
                Capsule().strokeBorder(isSelected ? tint : .clear, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// An entry type's symbol and name in a capsule of its colour
private struct LogTypeChip: View {
    let type: DeviceLogEntryType

    var body: some View {
        Label(type.logName, systemImage: type.logSymbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(type.logTint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(type.logTint.opacity(0.15), in: Capsule())
    }
}

extension DeviceLogEntryType {
    var logName: String {
        switch self {
        case .send:
            return LocalizedString("Sent", comment: "Communication log type for messages sent to the sensor or transmitter")
        case .receive:
            return LocalizedString("Received", comment: "Communication log type for messages received from the sensor or transmitter")
        case .connection:
            return LocalizedString("Connection", comment: "Communication log type for connection and status messages")
        case .error:
            return LocalizedString("Error", comment: "Communication log type for errors")
        case .delegate:
            return LocalizedString("Event", comment: "Communication log type for device events")
        case .delegateResponse:
            return LocalizedString("Response", comment: "Communication log type for responses to device events")
        }
    }

    var logSymbol: String {
        switch self {
        case .send:
            return "arrow.up.circle.fill"
        case .receive:
            return "arrow.down.circle.fill"
        case .connection:
            return "antenna.radiowaves.left.and.right"
        case .error:
            return "exclamationmark.triangle.fill"
        case .delegate:
            return "bell.fill"
        case .delegateResponse:
            return "arrowshape.turn.up.left.fill"
        }
    }

    var logTint: Color {
        switch self {
        case .send:
            return .blue
        case .receive:
            return .teal
        case .connection:
            return .indigo
        case .error:
            return .red
        case .delegate:
            return .orange
        case .delegateResponse:
            return .purple
        }
    }
}

#Preview {
    NavigationStack {
        CommunicationLogView(log: .previewSample, identifiers: { ["PreviewTransmitter01"] })
    }
}

private extension DeviceCommunicationLog {
    /// Made-up entries over two days, with identifiers for the redaction to hide
    static var previewSample: DeviceCommunicationLog {
        let log = DeviceCommunicationLog()
        let now = Date()
        let samples: [(TimeInterval, DeviceLogEntryType, String)] = [
            (-90_000, .connection, "Sensor/Transmitter Device change state to: Connecting"),
            (-89_990, .connection, "Connected to PreviewTransmitter01 at AA:BB:CC:DD:EE:01"),
            (-600, .send, "gen2 writing command: 0a0b0c0d0e0f00112233445566778899aabbccdd"),
            (-598, .receive, "received value: " + (1...60).map(String.init).joined(separator: ", ")),
            (-300, .delegate, "New sensor 0123456789abcdef discovered"),
            (-299, .delegateResponse, "Reading reported to Loop: 123 mg/dL"),
            (-120, .error, "Sensor error expiredSensor"),
            (-5, .connection, "No reading to report to Loop: 16 computed, 15 valid, newest valid 42 s old, filter start none"),
        ]
        for (offset, type, message) in samples {
            log.append(message, type: type, date: now + offset)
        }
        return log
    }
}
