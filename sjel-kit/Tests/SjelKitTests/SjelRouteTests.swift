import Foundation
import Testing
@testable import SjelKit

@Suite struct SjelRouteTests {
    static let all: [SjelRoute] = [
        .today, .soundscape, .sleep, .headphones, .reflect, .reflectCheckIn, .vault, .bike, .transit,
        .photos, .calendar, .documents, .rooms, .gear, .homelab, .web(.life), .web(.rooms), .webRecord(.places, "00000000-0000-4000-8000-000000000051"), .media(link: nil), .media(link: "https://example.com/v?a=1&b=2"),
        .goals, .goal("00000000-0000-4000-8000-000000000041"), .outfits, .mail, .map(record: nil), .map(record: "event:00000000-0000-4000-8000-000000000021"),
        .package("zod"), .package("@types/node"), .decision("sec-0042"),
        .project("own/alpha"), .project("own/alpha/web app"), .project("security"),
        .technology("TypeScript 7"), .technology("C++ & C#/x"), .technology("stack"),
        .securityTarget("own/alpha"), .securityTarget("brew/sample@3"), .securityTarget("npm/@sample/cli"),
        .securityTarget("Sämple 100% #1? & more"), .securityTarget("projects"),
    ] + SjelRoute.MacSection.allCases.map(SjelRoute.mac)

    @Test(arguments: all)
    func roundTrip(_ route: SjelRoute) {
        #expect(SjelRoute(url: route.url) == route, "\(route.url)")
    }

    @Test func olderLinksStayValid() {
        #expect(SjelRoute(url: URL(string: "sjel://security")!) == .mac(.security))
        #expect(SjelRoute(url: URL(string: "sjel://services")!) == .mac(.services))
        #expect(SjelRoute(url: URL(string: "sjel://agents")!) == .mac(.agents))
        #expect(SjelRoute(url: URL(string: "sjel://reflect/checkin")!) == .reflectCheckIn)
        #expect(SjelRoute(url: URL(string: "sjel://mac/projects")!) == .mac(.projects))
        #expect(SjelRoute(url: URL(string: "sjel://mac/security/")!) == .mac(.security))
        #expect(SjelRoute(url: URL(string: "sjel://mac/stack")!) == .mac(.stack))
        #expect(SjelRoute(url: URL(string: "sjel://mac/stack/TypeScript%207")!) == .technology("TypeScript 7"))
        #expect(SjelRoute(url: URL(string: "SJEL://Today")!) == .today)
    }

    @Test func rejectsUnknown() {
        #expect(SjelRoute(url: URL(string: "https://today")!) == nil)
        #expect(SjelRoute(url: URL(string: "sjel://nowhere")!) == nil)
        #expect(SjelRoute(url: URL(string: "sjel://mac/nowhere")!) == nil)
        #expect(SjelRoute(url: URL(string: "sjel://decision")!) == nil)
    }

    @Test func pages() {
        #expect(SjelRoute.package("zod").page == .mac(.projects))
        #expect(SjelRoute.project("own/alpha").page == .mac(.projects))
        #expect(SjelRoute.securityTarget("own/alpha").page == .mac(.security))
        #expect(SjelRoute.technology("uv").page == .mac(.stack) && SjelRoute.technology("uv").isDetail)
        #expect(SjelRoute.project("own/alpha").isDetail && SjelRoute.securityTarget("own/alpha").isDetail)
        #expect(SjelRoute.decision("x").page == .mac(.needsYou))
        #expect(SjelRoute.media(link: "a").page == .media(link: nil))
        #expect(SjelRoute.webRecord(.places, "a").page == .web(.places) && SjelRoute.webRecord(.places, "a").parent == .web(.places))
        #expect(SjelRoute.sleep.page == .soundscape)
        #expect(SjelRoute.sleep.trail == [.today, .soundscape, .sleep])
        #expect(SjelRoute.package("zod").isDetail)
        #expect(SjelRoute.decision("x").isDetail)
        #expect(!SjelRoute.media(link: "a").isDetail)
        #expect(!SjelRoute.mac(.projects).isDetail)
        #expect(!SjelRoute.reflectCheckIn.isDetail)
    }

    @Test func aWebRecordHasANativeLinkWhereItCanBeChosen() {
        #expect(SjelRoute.webRecord(.world, "event:a").nativeRecord == .map(record: "event:a"))
        #expect(SjelRoute.webRecord(.tasks, "a").nativeRecord == .task("a"))
        #expect(SjelRoute.webRecord(.people, "a").nativeRecord == .webRecord(.people, "a") && SjelRoute.web(.tasks).nativeRecord == .web(.tasks))
    }

    @Test func historyReplacesItsSteps() {
        var history = NavigationHistory()
        for route in [SjelRoute.tasks, .web(.tasks), .gear, .web(.life), .rooms] { history.open(route) }
        history.goBack()
        history.replace { $0 == .web(.tasks) ? .tasks : $0 == .web(.life) ? .goals : $0 }
        #expect(history.current == .goals && history.canGoForward)
        history.goBack()
        #expect(history.current == .gear)
        history.goBack()
        #expect(history.current == .tasks)
        history.goBack()
        #expect(history.current == .today && !history.canGoBack, "two equal steps are one")
    }

    @Test func trailStartsAtToday() {
        #expect(SjelRoute.package("zod").trail == [.today, .mac(.needsYou), .mac(.projects), .package("zod")])
        #expect(SjelRoute.securityTarget("own/alpha").trail == [.today, .mac(.needsYou), .mac(.security), .securityTarget("own/alpha")])
        #expect(SjelRoute.technology("uv").trail == [.today, .mac(.needsYou), .mac(.stack), .technology("uv")])
        #expect(SjelRoute.decision("x").trail == [.today, .mac(.needsYou), .decision("x")])
        #expect(SjelRoute.today.trail == [.today])
    }
}

@Suite struct NavigationHistoryTests {
    @Test func backAndForward() {
        var history = NavigationHistory()
        history.open(.mac(.needsYou))
        history.open(.decision("a"))
        history.goBack()
        #expect(history.current == .mac(.needsYou))
        #expect(history.canGoForward)
        history.goForward()
        #expect(history.current == .decision("a"))
        history.goBack()
        history.open(.photos)
        #expect(!history.canGoForward, "opening a new route clears Forward")
    }

    @Test func reopeningCurrentIsNoStep() {
        var history = NavigationHistory()
        history.open(.today)
        #expect(!history.canGoBack)
    }

    @Test func backIsBounded() {
        var history = NavigationHistory()
        for index in 0..<(NavigationHistory.limit + 10) { history.open(.decision("\(index)")) }
        var steps = 0
        while history.canGoBack { history.goBack(); steps += 1 }
        #expect(steps == NavigationHistory.limit)
    }
}
