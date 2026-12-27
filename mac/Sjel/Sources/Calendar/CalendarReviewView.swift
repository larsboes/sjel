import EventKit
import SjelKit
import SwiftUI

@MainActor private enum CalendarReviewCache {
    static var last: CalendarReview?
    static var loadState = CachedLoadState()
}

struct CalendarReviewView: View {
    private enum Mode: String, CaseIterable {
        case calendars = "Calendars", duplicates = "Duplicates", moves = "Move Preview", obsidian = "Obsidian Preview"
    }

    @State private var review: CalendarReview? = EKEventStore.authorizationStatus(for: .event) == .fullAccess ? CalendarReviewCache.last : nil
    @State private var loadState = CalendarReviewCache.loadState
    @State private var loading = false
    @State private var error: String?
    @State private var mode: Mode = .calendars
    @State private var sourceID: String?
    @State private var targetID: String?
    @State private var titleContains = ""
    @State private var showingExportComparison = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let error {
                ContentUnavailableView("Can’t Read Calendars", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if let review {
                if review.groups.isEmpty {
                    ContentUnavailableView("No Connected Calendars", systemImage: "calendar",
                                           description: Text("Check the accounts enabled in Apple Calendar, then refresh."))
                } else {
                    HStack(spacing: 12) {
                        Picker("Review view", selection: $mode) {
                            ForEach(Mode.allCases, id: \.self) { item in
                                Text(modeTitle(item, in: review)).tag(item)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 520)
                        Spacer()
                        Text("\(dateRange(review.range)) · Read-only")
                            .font(.callout)
                            .foregroundStyle(SjelText.secondary)
                    }
                    switch mode {
                    case .calendars: calendars(review)
                    case .duplicates: duplicates(review)
                    case .moves: movePreview(review)
                    case .obsidian: VaultCalendarPreviewView(calendarReview: review)
                    }
                }
            } else if !loading {
                ContentUnavailableView {
                    Label("Review the Next \(CalendarReview.reviewDays) Days", systemImage: "calendar")
                } description: {
                    Text("Read the accounts connected to Apple Calendar. Sjel doesn’t move, edit, or delete events.")
                } actions: {
                    Button("Scan Calendars") { load() }
                        .buttonStyle(.glassProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Reading calendars…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(SjelSpacing.l)
        .frame(minWidth: 640, maxWidth: .infinity, minHeight: 530, maxHeight: .infinity, alignment: .topLeading)
        .toolbar {
            ToolbarItemGroup {
                if let review {
                    Text("\(review.eventCount) events · \(review.groups.count) calendars")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(SjelText.secondary)
                }
                Button("Compare .ics…", systemImage: "calendar.badge.checkmark") { showingExportComparison = true }
                    .disabled(loading)
                Button(review == nil ? "Scan Calendars" : "Refresh", systemImage: "arrow.clockwise") { load() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(loading)
                    .help(loadState.refreshHelp("Read Apple Calendar again"))
            }
        }
        .task {
            if EKEventStore.authorizationStatus(for: .event) == .fullAccess {
                if !loading { load() }
            } else {
                review = nil
                CalendarReviewCache.last = nil
            }
        }
        .sheet(isPresented: $showingExportComparison) { CalendarExportComparisonView() }
    }

    private func modeTitle(_ item: Mode, in review: CalendarReview) -> String {
        if item == .duplicates, !review.duplicates.isEmpty {
            return "Duplicates (\(review.duplicates.count))"
        }
        return item.rawValue
    }

    private func calendarColor(for id: String) -> Color {
        let palette: [Color] = [.blue, .teal, .indigo, .orange, .pink, .green, .purple]
        let hash = id.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }

    private func upcomingEvents(in review: CalendarReview) -> [(event: ReviewEvent, calendarLabel: String)] {
        let now = Date.now
        return review.groups
            .flatMap { group in group.events.map { ($0, group.calendar.label) } }
            .filter { $0.0.end >= now }
            .sorted { $0.0.start < $1.0.start }
    }

    private func calendars(_ review: CalendarReview) -> some View {
        let upcoming = upcomingEvents(in: review)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !upcoming.isEmpty {
                    comingUpStrip(upcoming)
                }
                ForEach(review.groups) { group in
                    let tint = calendarColor(for: group.id)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(tint)
                                .frame(width: 8, height: 8)
                            Text(group.calendar.label)
                                .font(.headline)
                            Spacer()
                            Text(group.events.isEmpty ? "No events" : "\(group.events.count) event\(group.events.count == 1 ? "" : "s")")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(SjelText.secondary)
                        }
                        if group.events.isEmpty {
                            Text("No events in this range")
                                .font(.callout)
                                .foregroundStyle(SjelText.secondary)
                                .padding(.vertical, SjelSpacing.xs)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(group.events.enumerated()), id: \.element.id) { idx, event in
                                    eventRow(event, accent: tint)
                                    if idx + 1 < group.events.count {
                                        Divider().padding(.leading, SjelSpacing.m)
                                    }
                                }
                            }
                            .sjelCardSurface()
                        }
                    }
                }
            }
            .padding(.bottom, SjelSpacing.s)
        }
    }

    private func comingUpStrip(_ upcoming: [(event: ReviewEvent, calendarLabel: String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Coming up")
                    .font(.headline)
                Spacer()
                Text("\(upcoming.count) left in range")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(SjelText.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(upcoming.prefix(5), id: \.event.id) { item in
                        let tint = calendarColor(for: item.event.calendarID)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text(dayBadge(for: item.event.start))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(tint.opacity(0.15), in: Capsule())
                                    .foregroundStyle(tint)
                                Spacer(minLength: 4)
                                Text(item.calendarLabel)
                                    .font(.caption)
                                    .foregroundStyle(SjelText.secondary)
                                    .lineLimit(1)
                            }
                            Text(item.event.displayTitle)
                                .font(.callout.weight(.semibold))
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            HStack(spacing: 4) {
                                Image(systemName: "clock")
                                    .font(.caption)
                                    .foregroundStyle(SjelText.secondary)
                                Text(compactTimeSpan(item.event))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(SjelText.secondary)
                            }
                        }
                        .padding(SjelSpacing.m)
                        .frame(width: 220, alignment: .leading)
                        .sjelCardSurface()
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func duplicates(_ review: CalendarReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Possible duplicates share a title and the same start and end. They may be intentional.")
                .font(.callout)
                .foregroundStyle(SjelText.secondary)
            if review.duplicates.isEmpty {
                ContentUnavailableView("No Likely Duplicates", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let labels = Dictionary(uniqueKeysWithValues: review.groups.map { ($0.id, $0.calendar.label) })
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(review.duplicates) { duplicate in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(duplicate.events[0].displayTitle)
                                        .font(.headline)
                                    Spacer()
                                    Text("\(duplicate.events.count) copies")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color.orange.opacity(0.15), in: Capsule())
                                        .foregroundStyle(.orange)
                                }
                                VStack(spacing: 0) {
                                    ForEach(Array(duplicate.events.enumerated()), id: \.element.id) { idx, event in
                                        eventRow(event, subtitle: labels[event.calendarID], accent: calendarColor(for: event.calendarID))
                                        if idx + 1 < duplicate.events.count {
                                            Divider().padding(.leading, SjelSpacing.m)
                                        }
                                    }
                                }
                                .sjelCardSurface()
                            }
                        }
                    }
                    .padding(.bottom, SjelSpacing.s)
                }
            }
        }
    }

    private func movePreview(_ review: CalendarReview) -> some View {
        let sources = review.groups.map(\.calendar).filter { !review.destinations(from: $0.id).isEmpty }
        let destinations = review.destinations(from: sourceID)
        let proposed = review.proposedMoves(from: sourceID, to: targetID, titleContains: titleContains)
        return VStack(alignment: .leading, spacing: 14) {
            if sources.isEmpty {
                ContentUnavailableView("No Eligible Calendar Pairs", systemImage: "calendar",
                                       description: Text("A preview needs two editable calendars in one account."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Move Rule (Dry-Run Preview)")
                        .font(.headline)
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("From").font(.callout).foregroundStyle(SjelText.secondary)
                            Picker("From", selection: $sourceID) {
                                Text("Choose calendar").tag(nil as String?)
                                ForEach(sources) { Text($0.label).tag(Optional($0.id)) }
                            }
                            .labelsHidden()
                            .onChange(of: sourceID) { targetID = nil }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Image(systemName: "arrow.right")
                            .foregroundStyle(SjelText.secondary)
                            .padding(.top, SjelSpacing.l)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("To").font(.callout).foregroundStyle(SjelText.secondary)
                            Picker("To", selection: $targetID) {
                                Text("Choose calendar").tag(nil as String?)
                                ForEach(destinations) { Text($0.label).tag(Optional($0.id)) }
                            }
                            .labelsHidden()
                            .disabled(destinations.isEmpty)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    TextField("Title contains", text: $titleContains, prompt: Text("Filter by title, e.g. Bahn"))
                        .textFieldStyle(.roundedBorder)
                    Text("Nothing is moved. Recurring events, invitations, events with guests, and likely duplicates are excluded.")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                }
                .padding(SjelSpacing.l)
                .sjelCardSurface()

                if !proposed.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(proposed.count) eligible event\(proposed.count == 1 ? "" : "s")")
                            .font(.subheadline.weight(.semibold))
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(proposed.enumerated()), id: \.element.id) { idx, event in
                                    eventRow(event, accent: calendarColor(for: event.calendarID))
                                    if idx + 1 < proposed.count {
                                        Divider().padding(.leading, SjelSpacing.m)
                                    }
                                }
                            }
                            .sjelCardSurface()
                        }
                    }
                } else if sourceID != nil, targetID != nil, !titleContains.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("No Eligible Matches", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("Set a Move Rule", systemImage: "arrow.right",
                                           description: Text("Pick two calendars in the same account and enter part of a title to preview matches."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func eventRow(_ event: ReviewEvent, subtitle: String? = nil, accent: Color = .accentColor) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(accent)
                .frame(width: 3, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.displayTitle)
                    .font(.callout.weight(.medium))
                HStack(spacing: 6) {
                    Text(eventTime(event))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(SjelText.secondary)
                    if let subtitle {
                        Text("· \(subtitle)")
                            .font(.callout)
                            .foregroundStyle(SjelText.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SjelSpacing.m)
        .padding(.vertical, 9)
    }

    private func dayBadge(for date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.abbreviated).day())
    }

    private func compactTimeSpan(_ event: ReviewEvent) -> String {
        if event.allDay { return "All day" }
        let start = event.start.formatted(.dateTime.hour().minute())
        let end = event.end.formatted(.dateTime.hour().minute())
        return "\(start) → \(end)"
    }

    private func dateRange(_ range: Range<Date>) -> String {
        (range.lowerBound..<range.upperBound.addingTimeInterval(-1))
            .formatted(.interval.year().month(.abbreviated).day())
    }

    private func eventTime(_ event: ReviewEvent) -> String {
        if event.allDay {
            let last = max(event.start, event.end.addingTimeInterval(-1))
            let date = (event.start..<last).formatted(.interval.month(.abbreviated).day())
            return "\(date) · All day"
        }
        return (event.start..<event.end).formatted(.interval.month(.abbreviated).day().hour().minute())
    }

    private func load() {
        loading = true
        error = nil
        sourceID = nil
        targetID = nil
        Task {
            defer { loading = false }
            do {
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try await CalendarReviewReader.read()
                }.value
                review = loaded
                CalendarReviewCache.last = loaded
                loadState.markLoaded()
                CalendarReviewCache.loadState = loadState
            } catch {
                review = nil
                CalendarReviewCache.last = nil
                self.error = error.localizedDescription
            }
        }
    }
}
