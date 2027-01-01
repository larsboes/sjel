import HomelabKit
import RoomsKit
import RoomsUI
import SjelKit
import SoundscapeKit
import SoundscapeUI
import SwiftUI

/// Shared local `CardSpec` inbox and audited action registry for Mac Today.
@MainActor
enum MacCardInbox {
    static let store = CardSpecStore(directory: CardSpecStore.defaultDirectory())
    static let actions: SjelActionRegistry = {
        let registry = SjelActionRegistry(auditURL: CardSpecStore.defaultDirectory().appending(path: "actions.jsonl"))
        registry.register(SjelAction(id: "card.answer", title: "Answer card", systemImage: "checkmark.circle", risk: .localWrite)) { targetID, payload in
            guard let cardID = targetID else { return .success(nil) }
            let response = CardSpecResponse(
                cardID: cardID,
                actionID: payload["actionID"] ?? "card.answer",
                value: payload["value"],
                source: "mac.today"
            )
            do {
                try store.writeResponse(response)
                return .success(response.value ?? response.actionID)
            } catch {
                return .failure(error)
            }
        }
        return registry
    }()
}

extension SjelWindow {
    /// The page of an area, or the record of it that a link names.
    private func webScreen(_ area: SjelWebArea) -> SjelWebScreen {
        if case .webRecord(let named, let id) = navigator.current, named == area {
            return SjelWebScreen(server: SjelPaths.webApp, record: area.path + [id])
        }
        return SjelWebScreen(server: SjelPaths.webApp, area: area)
    }

    /// The page of the selected tool.
    @ViewBuilder var detail: some View {
        switch tool {
        case .today:
            TodayDashboardView(
                soundscape: soundscape,
                sleep: sleep,
                sony: sony,
                updater: updater,
                onSelectTool: { tool = $0 },
                onOpenSleep: {
                    soundscapePage = .sleep
                    tool = .soundscape
                },
                onOpenMusicQueue: {
                    media.showQueue = true
                    tool = .media
                },
                onOpenActions: {
                    appInventoryTab = .actionQueue
                    tool = .appsInventory
                },
                onOpenWeeklySweep: { showWeeklySweep = true },
                onPopOutSoundscape: onPopOutSoundscape,
                cardStore: MacCardInbox.store,
                actions: MacCardInbox.actions
            )
            .navigationTitle("Today")
        case .plan:
            MacTasksPage()
        case .weekReview:
            MacWeekPage { showWeeklySweep = true }
        case .events:
            MacEventsPage()
        case .goals:
            MacGoalsPage()
        case .outfits:
            OutfitsPage(gear: RoomsCache.gear, book: MacPlan.books.outfits, hour: MacPlan.hour)
        case .worldMap:
            MacWorldMap().navigationTitle("Map")
        case .mail:
            MacMailPage()
        case .photoReview:
            PhotoWorkspace().navigationTitle("Photo Review")
        case .calendarReview:
            CalendarReviewView().navigationTitle("Calendar Review")
        case .documents:
            DocumentReviewView().navigationTitle("Document Review")
        case .week, .timeline, .hours, .tasks, .projects, .reading, .investments, .board, .journal, .people, .planner, .graph, .places, .roomsWeb, .wishlist, .atlas, .techMap:
            if let area = tool?.webArea {
                webScreen(area).navigationTitle(area.title)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if area == .reading, let queue = SjelPaths.sharedItems, let store = SjelPaths.records {
                            ReadingRefusals(queue: queue, store: store)
                        }
                    }
            }
        case .finance:
            FinanceView().navigationTitle("Finance")
        case .trip:
            TripView().navigationTitle("Trip")
        case .rooms:
            RoomsView().navigationTitle("Rooms")
        case .gear:
            MacGearGalleryView().navigationTitle("Gear")
        case .media:
            MediaView(job: media).navigationTitle("Media")
        case .soundscape:
            SoundscapeView(player: soundscape, night: sleep, page: $soundscapePage, scrollsWhenNeeded: true,
                           handoffType: SjelHandoff.activityType)
                .navigationTitle("Soundscape")
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .toolbar {
                    Button("Pop Out Soundscape", systemImage: "macwindow.on.rectangle", action: onPopOutSoundscape)
                        .help("Pop Out Soundscape (⌘⌥S)")
                        .accessibilityIdentifier("sjel.soundscape.popOut")
                }
        case .appsInventory:
            AppInventoryView(tab: $appInventoryTab, updater: updater).navigationTitle("Apps & Security")
        case .services:
            ServicesView().navigationTitle("Ports & Services")
        case .homelab:
            HomelabView().navigationTitle("Homelab")
        case .sonyHeadphones:
            SonyHeadphonesView(controller: sony).navigationTitle("Sony Headphones")
        case .agents:
            AgentsView().navigationTitle("AI Agents")
        case .systemPermissions, nil:
            // Permissions moved to the Settings window. An old saved selection lands on Today.
            ContentUnavailableView("Choose a tool", systemImage: "sidebar.left")
                .onAppear { if tool == .systemPermissions { tool = .today } }
        }
    }
}
