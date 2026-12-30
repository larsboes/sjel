import Foundation
import Testing
@testable import SjelKit

/// The app tests rest on these answers, so they must fit the readers.
@Suite @MainActor struct SampleHomelabServerTests {
    private func model<Answer: HomelabAnswer>(_ server: SampleHomelabServer, _: Answer.Type) -> SavedAnswerModel<Answer> {
        SavedAnswerModel(SavedAnswer(server: SampleHomelabServer.address, folder: .temporaryDirectory.appending(path: UUID().uuidString), send: server.send))
    }

    @Test func everyAnswerIsReadable() async throws {
        let server = SampleHomelabServer()
        let projects = model(server, HomelabProjects.self), tools = model(server, HomelabTools.self), map = model(server, HomelabMap.self)
        await projects.refresh()
        await tools.refresh()
        await map.refresh()
        #expect([projects.problem, tools.problem, map.problem] == [nil, nil, nil])
        #expect(tools.answer?.areas(verdict: "hold").flatMap(\.technologies).map(\.name) == ["React"])
        #expect(tools.answer?.repositories(filter: .own).map(\.stars) == [14, 3])
        let names = map.answer?.neighbours(of: "project:own/harbour-map").map(\.nodes.count)
        #expect(names == [5, 5], "More than fit around the middle of the map")
    }

    @Test func aFailureKeepsTheAnswerAndSaysWhy() async {
        let down = model(SampleHomelabServer(isDown: true), HomelabProjects.self)
        #expect(down.isStarting)
        await down.refreshIfOld()
        #expect(!down.isStarting && down.answer == nil && down.problem != nil)
    }
}
