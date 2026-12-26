import Foundation
import Testing
@testable import HomelabKit

@MainActor @Suite struct HomelabFixtureTests {
    @Test func activeOnlyInAppTests() {
        #expect(HomelabFixture.isActive(arguments: ["Sjel", "--ui-testing"], environment: [:]))
        #expect(HomelabFixture.isActive(arguments: ["Sjel"], environment: ["XCTestConfigurationFilePath": "/x"]))
        #expect(!HomelabFixture.isActive(arguments: ["Sjel", "--open-tab", "vault"], environment: [:]))
    }

    @Test func storeLoadsTheMadeUpNode() async {
        let store = HomelabStore(seed: HomelabFixture.node, macURL: MacHealth.endpoint, defaults: HomelabFixture.defaults) {
            try await HomelabFixture.transport(URLRequest(url: $0)).0
        }
        await store.refreshView()
        #expect(store.reports.map(\.node.name) == [HomelabFixture.node.name, "example-pc"])
        #expect(store.reports.last?.state == .off)
        #expect(store.reports.first?.status?.services.first?.isActive == true)
        #expect(store.attention == nil)
        #expect(store.mac?.thermal == "nominal")
    }

    @Test func refusesEverythingElse() async {
        var write = URLRequest(url: HomelabFixture.node.statusURL)
        write.httpMethod = "POST"
        for request in [URLRequest(url: HomelabTests.node.statusURL), URLRequest(url: URL(string: "https://api.github.com/")!), write] {
            await #expect(throws: URLError.self) { try await HomelabFixture.transport(request) }
        }
    }
}
