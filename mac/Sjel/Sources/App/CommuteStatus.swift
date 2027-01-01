import EventKit
import Foundation
import SjelKit

struct UpcomingEventLeaveBy: Sendable, Equatable {
    let title: String
    let location: String
    let startDate: Date
    var p95Headline: String?
}

/// Read-only view model for `~/.local/state/sjel/rail/commute-latest.json`, written by `rail commute`.
struct CommuteSnapshot: Sendable, Equatable {
    struct Corridor: Identifiable, Sendable, Equatable {
        let id: String
        let name: String
        let status: String
        let legsSummary: String
        let scheduledMin: Int?
        let expectedMin: Int?
        let p90Min: Int?
        let transferConfidencePct: Int
        let exclusiveTrack: Bool
        let reasons: [String]
    }

    /// The motorway section that `rail` watches. Files from before December 2026 have no `section`.
    struct Road: Sendable, Equatable {
        let highway: String?
        let section: String?

        var name: String {
            let parts = [highway, section].compactMap(\.self).filter { !$0.isEmpty }
            return parts.isEmpty ? "Road" : parts.joined(separator: " ")
        }
        var shortName: String { highway.flatMap { $0.isEmpty ? nil : $0 } ?? name }
    }

    let observedAt: Date?
    let direction: String
    let origin: String?
    let destination: String?
    /// The watched road section, when it is closed.
    let closedRoad: Road?
    let congestionFactor: Double
    let headline: String
    let corridors: [Corridor]

    var recommended: Corridor? {
        corridors.first { $0.status == "recommended" } ?? corridors.first
    }

    static var latestURL: URL {
        let base: URL
        if let xdg = ProcessInfo.processInfo.environment["XDG_STATE_HOME"], !xdg.isEmpty {
            base = URL(fileURLWithPath: xdg)
        } else {
            base = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/state")
        }
        return base.appending(path: "sjel/rail/commute-latest.json")
    }

    static func load(from url: URL = latestURL) -> CommuteSnapshot? {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let iso = ISO8601DateFormatter()
        let observed = (root["observed_at"] as? String).flatMap { iso.date(from: $0) }
        let road = root["road_status"] as? [String: Any] ?? [:]
        let rawCorridors = root["corridors"] as? [[String: Any]] ?? []
        let corridors: [Corridor] = rawCorridors.compactMap { row in
            guard let id = row["corridor_id"] as? String,
                  let name = row["corridor_name"] as? String else { return nil }
            return Corridor(
                id: id,
                name: name,
                status: row["status"] as? String ?? "ok",
                legsSummary: row["legs_summary"] as? String ?? "",
                scheduledMin: row["scheduled_min"] as? Int,
                expectedMin: row["expected_min"] as? Int,
                p90Min: row["p90_min"] as? Int,
                transferConfidencePct: row["transfer_confidence_pct"] as? Int ?? 0,
                exclusiveTrack: row["exclusive_track"] as? Bool ?? true,
                reasons: row["reasons"] as? [String] ?? []
            )
        }
        return CommuteSnapshot(
            observedAt: observed,
            direction: root["direction"] as? String ?? "morning",
            origin: root["origin"] as? String,
            destination: root["destination"] as? String,
            closedRoad: road["road_closed"] as? Bool == true
                ? Road(highway: road["highway"] as? String, section: road["section"] as? String) : nil,
            congestionFactor: road["congestion_factor"] as? Double ?? 1.0,
            headline: root["headline"] as? String ?? "",
            corridors: corridors
        )
    }

    /// The `uv` arguments for a `rail` command. The script name is needed: uv installs no `rail` command,
    /// because the project has no build system.
    static func railArguments(_ command: [String]) -> [String] {
        ["run", "--directory", SjelPaths.repoRoot.appending(path: "rail").path, "rail.py"] + command
    }

    /// Runs `rail commute check [--reverse]` and reloads the latest JSON.
    static func refresh(reverse: Bool = false) async -> (snapshot: CommuteSnapshot?, error: String?) {
        await Task.detached(priority: .utility) {
            let uv = SjelPaths.uv
            guard let uv else {
                return (load(), "uv is not installed (brew install uv).")
            }
            var args = railArguments(["commute", "check", "--json"])
            if reverse { args.append("--reverse") }
            do {
                let res = try Subprocess.run(uv, arguments: args)
                if res.exitCode != 0 {
                    let msg = res.stderrText.split(separator: "\n").last.map(String.init) ?? "rail commute failed"
                    return (load(), msg)
                }
                return (load(), nil)
            } catch {
                return (load(), error.localizedDescription)
            }
        }.value
    }

    /// Keep the first appointment and the first journey distinct. Never request permission on launch.
    /// Timed events from now until `end` that the owner did not decline, or nil without full Calendar access.
    /// Today passes the end of tomorrow, so the next event shows overnight too.
    static func upcomingEvents(until end: Date) -> [UpcomingEventLeaveBy]? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let store = EKEventStore()
        let choice = CalendarChoice.load(), now = Date()
        let pred = store.predicateForEvents(withStart: now, end: end, calendars: nil)
        let events = store.events(matching: pred)
            .filter { !$0.isAllDay && $0.startDate > now && choice.shows($0) }
            .sorted { $0.startDate < $1.startDate }

        return events.map { ev in
            var loc = (ev.location ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = loc.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.contains("zoom.us") || lower.contains("meet.google") || lower.contains("teams.microsoft") {
                loc = ""
            }
            return UpcomingEventLeaveBy(
                title: ev.title ?? "Upcoming event",
                location: loc,
                startDate: ev.startDate,
                p95Headline: nil
            )
        }
    }

    /// The titles of today's all-day events. Empty without access.
    static func allDayEvents(calendar: Calendar = .current) -> [String] {
        let start = calendar.startOfDay(for: .now)
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess, let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        let store = EKEventStore(), choice = CalendarChoice.load()
        let titles = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .filter { $0.isAllDay && choice.shows($0) }.compactMap(\.title)
        return Set(titles).sorted()
    }

    /// Runs `rail reliable --from Home --to <location> --arrive-by HH:MM --confidence 95 --json`.
    static func computeLeaveByP95(for event: UpcomingEventLeaveBy) async -> String {
        await Task.detached(priority: .utility) {
            let uv = SjelPaths.uv
            guard let uv else { return "uv not installed" }
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "HH:mm"
            let deadline = fmt.string(from: event.startDate)
            let args = railArguments([
                "reliable",
                "--from", "Home",
                "--to", event.location,
                "--arrive-by", deadline,
                "--confidence", "95",
                "--json",
            ])
            do {
                let res = try Subprocess.run(uv, arguments: args)
                if let obj = try? JSONSerialization.jsonObject(with: res.stdout) as? [String: Any],
                   let headline = obj["headline"] as? String {
                    return headline
                }
                return res.stderrText.split(separator: "\n").last.map(String.init) ?? "Could not route to \(event.location)"
            } catch {
                return error.localizedDescription
            }
        }.value
    }
}
