import LearningKit
import RoomsKit
import SoundscapeKit
import SwiftUI

extension SjelWindow {
    /// Everything in the Command Palette (⌘K).
    var paletteActions: [PaletteAction] {
        // The other tools stand between these and the commands. A new tool joins the first ones.
        let later: [SjelTool] = [.homelab, .services, .agents, .soundscape, .sonyHeadphones, .systemPermissions]
        var items = SjelTool.allCases.filter { !later.contains($0) }.map(openAction)
        items += [
            PaletteAction(id: "plan.reminders", title: "Copy Reminders into Tasks…", subtitle: "Choose the lists of Apple Reminders, once", systemImage: "square.and.arrow.down", category: "Actions") {
                tool = .plan
                MacPlan.books.copiesReminders = true
            },
            PaletteAction(id: "nav.actions", title: "Action Queue", subtitle: "Deploy Sjel, safe package updates, security & cleanup", systemImage: "checklist", category: "Deploy & Maintenance") {
                appInventoryTab = .actionQueue
                tool = .appsInventory
            },
            PaletteAction(id: "sweep.weekly", title: "Weekly Sweep (Inbox Zero)", subtitle: "Unified triage across Photos, Security, Vault Inbox & Deploy", systemImage: "sparkles.rectangle.stack", category: "Deploy & Maintenance") {
                showWeeklySweep = true
            },
            PaletteAction(id: "deploy.everywhere", title: "Deploy Sjel (Mac, iPhone & Watch)", subtitle: "Push to reachable iOS/Watch devices, then rebuild & relaunch Mac", systemImage: "shippingbox.and.arrow.backward.fill", category: "Deploy & Maintenance") {
                appInventoryTab = .actionQueue
                tool = .appsInventory
                Task {
                    if updater.availablePhoneName == nil {
                        await updater.refreshDevices()
                    }
                    updater.deployEverywhere()
                }
            },
            PaletteAction(id: "deploy.mac", title: "Rebuild & Relaunch Sjel on Mac", subtitle: "Build latest Mac checkout and relaunch cleanly", systemImage: "laptopcomputer", category: "Deploy & Maintenance") {
                appInventoryTab = .actionQueue
                tool = .appsInventory
                updater.rebuildAndRelaunch()
            },
            openAction(.homelab), openAction(.services), openAction(.agents),
            PaletteAction(id: "nav.security", title: "Security Findings", subtitle: "Jump directly to the Security & Supply-Chain tab", systemImage: "exclamationmark.shield.fill", category: "Navigation") { onOpenSecurity() },
            PaletteAction(id: "nav.stack", title: "Stack", subtitle: "Which technology for what, and which projects use it", systemImage: "square.stack.3d.up", category: "Navigation") {
                appInventoryTab = .stack
                tool = .appsInventory
            },
            PaletteAction(id: "nav.storage", title: "Storage Review", subtitle: "Inspect allocated disk space across Mac tools", systemImage: "internaldrive", category: "Navigation") {
                appInventoryTab = .storage
                tool = .appsInventory
            },
            openAction(.soundscape), openAction(.sonyHeadphones),
            PaletteAction(id: "nav.connections", title: "Connections & Keys", subtitle: "Check Gmail and the web app, reconnect or manage API keys", systemImage: "key", category: "Navigation") {
                ConnectionSettings.shared.open(.connections, using: openSettings)
            },
            openAction(.systemPermissions),
            PaletteAction(id: "sound.toggle", title: soundscape.isPlaying ? "Pause Soundscape" : "Play Soundscape", subtitle: "Current sound: \(soundscape.soundTitle)", systemImage: soundscape.isPlaying ? "pause.circle" : "play.circle", category: "Soundscape", shortcut: SjelShortcut.playPause.label) { soundscape.togglePlayPause() },
            PaletteAction(id: "sound.popout", title: "Pop Out Soundscape", subtitle: "Open a separate player window", systemImage: "macwindow", category: "Soundscape", shortcut: SjelShortcut.popOut.label) { onPopOutSoundscape() },
            PaletteAction(id: "sound.flow", title: soundscape.flowCycle.isEnabled ? "Stop Flow 25/5" : "Start Flow 25/5", subtitle: "Pomodoro focus timer", systemImage: "timer", category: "Soundscape", shortcut: SjelShortcut.flow.label) { soundscape.toggleFlowCycle() },
            PaletteAction(id: "sound.25m", title: "Start 25m Focus Session", subtitle: "Switch to Focus and start a 25-minute timer", systemImage: "timer.circle", category: "Soundscape") {
                soundscape.mode = .focus
                soundscape.startTimedSession(minutes: 25)
                if !soundscape.isPlaying { soundscape.togglePlayPause() }
            },
            PaletteAction(id: "learn.next", title: "Next Vocab / Affirmation", subtitle: "Advance your Learn & Reflect card everywhere", systemImage: "text.book.closed.fill", category: "Learn") {
                let count = max(1, learning.cards.count)
                learning.currentIndex = (learning.currentIndex + 1) % count
                learning.selectCard(learning.currentCard)
            },
            PaletteAction(id: "learn.speak", title: "Speak Current Vocab Word", subtitle: "Pronounce the active Learn & Reflect card", systemImage: "speaker.wave.2.fill", category: "Learn") {
                let card = learning.currentCard
                Task { @MainActor in
                    LearningSpeech.shared.speak(card.title, tag: card.tag)
                }
            },
            PaletteAction(id: "cli.feeds", title: "CLI: Feed Triage", subtitle: "Open feed-triage in a Rex pane", systemImage: "dot.radiowaves.up.forward", category: "CLIs") {
                try? RexPane.open(["uv", "run", "--directory", "feed-triage", "feed_triage.py", "preview"])
            },
            PaletteAction(id: "cli.mail", title: "CLI: Mail Triage", subtitle: "Open mail-triage in a Rex pane", systemImage: "envelope.badge", category: "CLIs") {
                try? RexPane.open(["uv", "run", "--directory", "mail-triage", "mail-triage", "--help"])
            },
            PaletteAction(id: "cli.rail", title: "CLI: Rail Watch", subtitle: "Show the Sparpreis fares of planned trips in a Rex pane", systemImage: "tram.fill", category: "CLIs") {
                try? RexPane.open(["uv", "run", "--directory", "rail", "rail.py", "sparpreis-watch", "--dry-run"])
            },
            PaletteAction(id: "cli.finance", title: "CLI: Finance Overview", subtitle: "Open finance overview in a Rex pane", systemImage: "eurosign.circle", category: "CLIs") {
                try? RexPane.open(FinanceOverviewStore.terminalCommand)
            }
        ]
        for flat in paletteFlats {
            items.append(PaletteAction(id: "flat.\(flat.name)", title: "Flat: \(flat.name)", subtitle: "Open RoomPlan scans & 2D/3D fit check", systemImage: "cube", category: "Rooms") {
                tool = .rooms
            })
        }
        for preset in soundscape.customPresets {
            items.append(PaletteAction(id: "preset.\(preset.id.uuidString)", title: "Preset: \(preset.name)", subtitle: "Saved Soundscape mix (\(preset.mode.title))", systemImage: "slider.horizontal.3", category: "Saved Presets") {
                soundscape.applyPreset(preset)
                if !soundscape.isPlaying { soundscape.togglePlayPause() }
            })
        }
        for mode in SoundscapeMode.allCases {
            items.append(PaletteAction(id: "mode.\(mode.rawValue)", title: "Soundscape: \(mode.title)", subtitle: "Switch generative audio mode", systemImage: "waveform", category: "Soundscape Modes") {
                soundscape.mode = mode
                if !soundscape.isPlaying { soundscape.togglePlayPause() }
            })
        }
        return items
    }

    /// The ⌘K entry that opens a tool.
    private func openAction(_ target: SjelTool) -> PaletteAction {
        let info = target.info, entry = info.palette
        return PaletteAction(id: entry.id ?? "nav.\(info.name)", title: entry.title ?? info.title, subtitle: entry.subtitle,
                             systemImage: entry.symbol ?? info.symbol, category: "Navigation", shortcut: info.shortcut?.label) {
            if target == .systemPermissions { ConnectionSettings.shared.open(.general, using: openSettings) } else { tool = target }
        }
    }
}
