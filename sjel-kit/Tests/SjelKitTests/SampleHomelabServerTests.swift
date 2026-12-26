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
        let queue = model(server, HomelabQueue.self), projects = model(server, HomelabProjects.self), tools = model(server, HomelabTools.self), map = model(server, HomelabMap.self)
        await queue.refresh()
        await projects.refresh()
        await tools.refresh()
        await map.refresh()
        #expect([queue.problem, projects.problem, tools.problem, map.problem] == [nil, nil, nil, nil])
        #expect(queue.answer?.groups().failed.map(\.title) == ["Deploy check"])
        #expect(tools.answer?.areas(verdict: "hold").flatMap(\.technologies).map(\.name) == ["React"])
        #expect(tools.answer?.repositories(filter: .own).map(\.stars) == [14, 3])
        let names = map.answer?.neighbours(of: "project:own/harbour-map").map(\.nodes.count)
        #expect(names == [5, 5], "More than fit around the middle of the map")
    }

    @Test func aRetriedJobWaitsAgain() async throws {
        let server = SampleHomelabServer(), queue = model(server, HomelabQueue.self)
        await queue.refresh()
        let answer = try #require(queue.answer), job = try #require(answer.groups().failed.first)
        try await QueueControl(server: SampleHomelabServer.address, send: server.send).send(.retry, job, in: answer)
        await queue.refresh()
        #expect(queue.answer?.groups().failed.isEmpty == true)
        #expect(queue.answer?.groups().waiting.contains { $0.id == job.id } == true)
    }

    @Test func aFailureKeepsTheAnswerAndSaysWhy() async {
        let down = model(SampleHomelabServer(isDown: true), HomelabProjects.self)
        #expect(down.isStarting)
        await down.refreshIfOld()
        #expect(!down.isStarting && down.answer == nil && down.problem != nil)
    }
}
