import Foundation
import Testing
@testable import SjelKit

/// Cases that the web app writes and tests too, with the answer that they are about.
private func shared<Cases: Decodable>(_ name: String, _ type: Cases.Type) throws -> (answer: Data, cases: Cases) {
    let data = try Data(contentsOf: URL(filePath: #filePath).appending(path: "../../../../web/test/phone/\(name).json").standardizedFileURL)
    let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    return (try JSONSerialization.data(withJSONObject: #require(raw["answer"])), try JSONDecoder().decode(type, from: data))
}

@Suite struct HomelabMapTests {
    private struct Cases: Decodable {
        struct Group: Decodable, Equatable { let title, side: String; let ids: [String] }
        struct Search: Decodable { let text: String; let count: Int; let ids: [String] }
        let neighbours: [String: [Group]]
        let searches: [Search]
    }
    private func map() throws -> HomelabMap { try HomelabMap.read(shared("map-cases", Cases.self).answer, askedAt: nil) }

    @Test func neighboursAndMatchesAreThoseOfTheWebApp() throws {
        let cases = try shared("map-cases", Cases.self).cases, map = try map()
        #expect(map.nodes.count == cases.neighbours.count && map.nodes.count > 30)
        for node in map.nodes {
            // The order of the technologies beside a project is free, see the web test.
            let isPlace = node.kind == .project || node.kind == .mac
            let found = map.neighbours(of: node.id).map { group in
                let ids = group.nodes.map(\.id)
                return Cases.Group(title: group.title, side: group.side.rawValue, ids: isPlace && group.title == "Technologies" ? ids.sorted() : ids)
            }
            #expect(found == cases.neighbours[node.id], "\(node.id)")
        }
        for one in cases.searches {
            let found = map.search(one.text)
            #expect(found.count == one.count && found.nodes.map(\.id) == one.ids, "\(one.text)")
        }
        #expect(map.neighbours(of: "project:gone").isEmpty && map.node("project:gone") == nil)
    }

    @Test func aPartKeepsOnlyTheLinksBetweenItsNodes() throws {
        let map = try map(), overview = map.overview
        #expect(!overview.nodes.isEmpty && !overview.nodes.contains { $0.kind == .package })
        #expect(!overview.links.isEmpty && !overview.links.contains { $0.relation == .includes })
        func ends(_ map: HomelabMap) -> Set<String> { Set(map.links.map { "\(map.nodes[$0.from].id) \($0.relation) \(map.nodes[$0.to].id)" }) }
        #expect(ends(overview).isSubset(of: ends(map)))
        #expect(map.part { _ in true } == map)
    }

    @Test func newKindsStayAndABrokenLinkIsRefused() throws {
        func read(_ to: Int) throws -> HomelabMap {
            try HomelabMap.read(Data(#"""
            {"schema":1,"saved_at":0,"sources":[],"nodes":[
             {"id":"moon:1","kind":"moon","label":"Moon","detail":"","group":"","findings":0,"urgent":false,"size":4},
             {"id":"project:a","kind":"project","label":"a","detail":"","group":"","findings":0,"urgent":false}],
             "links":[{"from":0,"to":\#(to),"relation":"orbits"}]}
            """#.utf8), askedAt: nil)
        }
        let map = try read(1)
        #expect(map.nodes[0].kind == .other && map.links[0].relation == .other)
        #expect(map.neighbours(of: "moon:1").first?.nodes.map(\.id) == ["project:a"])
        #expect(throws: HomelabFailure.unsupported) { try read(2) }
    }
}

@Suite struct HomelabToolsTests {
    private struct Cases: Decodable {
        struct List: Decodable { let search, filter: String; let names: [String] }
        let technologies, packages, repositories: [List]
    }

    @Test func theListsAreThoseOfTheWebApp() throws {
        let (answer, cases) = try shared("tools-cases", Cases.self), tools = try HomelabTools.read(answer, askedAt: nil)
        for one in cases.technologies {
            #expect(tools.areas(search: one.search, verdict: one.filter).flatMap(\.technologies).map(\.name) == one.names, "\(one)")
        }
        for one in cases.packages {
            let filter = one.filter.isEmpty ? .all : try #require(HomelabTools.PackageFilter(rawValue: one.filter))
            #expect(tools.packages(search: one.search, filter: filter).map(\.id) == one.names, "\(one)")
        }
        for one in cases.repositories {
            let filter = one.filter.isEmpty ? .all : try #require(HomelabTools.RepositoryFilter(rawValue: one.filter))
            #expect(tools.repositories(search: one.search, filter: filter).map(\.name) == one.names, "\(one)")
        }
        let package = try #require(tools.packages?.first)
        #expect(tools.packages(user: package.uses[0].by).contains(package))
        #expect(tools.packages(kind: package.kind).allSatisfy { $0.kind == package.kind })
        let technology = try #require(tools.technologies?.first)
        #expect(tools.technology(technology.name) == technology && tools.technology("gone") == nil)
    }

    @Test func unknownListsAreNil() throws {
        let empty = Data(#"{"schema":1,"saved_at":0,"sources":[],"technologies":null,"packages":null,"repositories":null}"#.utf8)
        let tools = try HomelabTools.read(empty, askedAt: nil)
        #expect(tools.technologies == nil && tools.areas().isEmpty && tools.packages().isEmpty && tools.repositories().isEmpty)
    }
}
