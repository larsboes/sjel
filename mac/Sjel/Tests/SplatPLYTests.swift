import Foundation
import Testing
@testable import Sjel

struct SplatPLYTests {
    private let red = FixtureSplat(position: [1, 2, 3], color: [1, 0, 0])

    private func failure(_ data: Data) -> String? {
        do {
            _ = try SplatPLY.parse(data)
            return nil
        } catch { return error.localizedDescription }
    }

    @Test func readsTheTrainerLayout() throws {
        let cloud = try SplatPLY.parse(SplatFixture.ply([red]))
        #expect(cloud.count == 1 && cloud.degree == 0 && cloud.values.count == 14)
        #expect(Array(cloud.values[0..<3]) == [1, 2, 3])
        #expect(abs(cloud.values[3] - log(0.06)) < 1e-6)
        #expect(Array(cloud.values[6..<11]) == [1, 0, 0, 0, 6])
        #expect(abs(cloud.values[11] * SplatFixture.harmonicZero - 0.5) < 1e-6)
    }

    @Test func headerDecidesTheColumns() throws {
        var splat = red
        splat.rest = (0..<9).map(Float.init)
        let plain = try SplatPLY.parse(SplatFixture.ply([splat, red.with(rest: splat.rest)]))
        let shuffled = try SplatPLY.parse(SplatFixture.ply([splat, red.with(rest: splat.rest)], shuffled: true))
        #expect(plain == shuffled)
        // File: r0 r1 r2 g0 g1 g2 b0 b1 b2. RealityKit: r0 g0 b0 r1 g1 b1 r2 g2 b2.
        #expect(Array(plain.values[14..<23]) == [0, 3, 6, 1, 4, 7, 2, 5, 8])
    }

    @Test(arguments: [(0, 0), (9, 1), (24, 2), (45, 3)])
    func acceptsEveryDegree(rest: Int, degree: Int) throws {
        let cloud = try SplatPLY.parse(SplatFixture.ply([red.with(rest: Array(repeating: 0.5, count: rest))]))
        #expect(cloud.degree == degree)
        #expect(cloud.values.count == 11 + 3 * (degree + 1) * (degree + 1))
    }

    @Test func normalizesTheRotation() throws {
        var splat = red
        splat.rotation = [0, 0, 3, 4]
        #expect(Array(try SplatPLY.parse(SplatFixture.ply([splat])).values[6..<10]) == [0, 0, 0.6, 0.8])
        splat.rotation = .zero
        #expect(Array(try SplatPLY.parse(SplatFixture.ply([splat])).values[6..<10]) == [1, 0, 0, 0])
    }

    @Test func limitDropsTheFaintestAndKeepsTheOrder() throws {
        let splats = [3, -5, 1, 7, -2].enumerated().map { index, opacity in
            FixtureSplat(position: [Float(index), 0, 0], color: [1, 1, 1], opacity: Float(opacity))
        }
        let cloud = try SplatPLY.parse(SplatFixture.ply(splats), limit: 3)
        #expect(cloud.count == 3 && cloud.droppedFaint == 2)
        #expect((0..<3).map { cloud.values[$0 * 14] } == [0, 2, 3])
    }

    @Test func leavesOutDamagedSplats() throws {
        var broken = red
        broken.position.x = .nan
        let cloud = try SplatPLY.parse(SplatFixture.ply([broken, red]))
        #expect(cloud.count == 1 && cloud.droppedInvalid == 1 && cloud.values[0] == 1)
        #expect(failure(SplatFixture.ply([broken])) != nil)
    }

    @Test func rejectsMalformedFiles() throws {
        let good = SplatFixture.ply([red, red])
        func edited(_ old: String, _ new: String) -> Data {
            let range = good.range(of: Data(old.utf8))!
            return good.replacingCharacters(range, with: Data(new.utf8))
        }
        #expect(failure(Data()) != nil)
        #expect(failure(Data("not a ply".utf8)) != nil)
        #expect(failure(good.dropLast()) != nil)
        #expect(failure(Data("ply\n".utf8) + Data(repeating: 65, count: 100_000)) != nil)
        #expect(failure(edited("binary_little_endian", "ascii")) != nil)
        #expect(failure(edited("element vertex 2", "element vertex 0")) != nil)
        #expect(failure(edited("element vertex 2", "element vertex -2")) != nil)
        #expect(failure(edited("element vertex 2", "element vertex 9223372036854775807")) != nil)
        #expect(failure(edited("element vertex 2", "element vertex 2000000000")) != nil)
        #expect(failure(edited("property float opacity", "property float other")) != nil)
        #expect(failure(edited("property float opacity", "property int opacity")) != nil)
        #expect(failure(edited("property float nx", "property list uchar int nx")) != nil)
        #expect(failure(edited("property float ny", "property float nx")) != nil)
        #expect(failure(SplatFixture.ply([red.with(rest: [1, 2, 3])])) != nil)
        // A slice does not start at index zero.
        #expect(try SplatPLY.parse((Data([0, 0, 0]) + good).dropFirst(3)).count == 2)
    }

    /// The size of a real room. It also shows the load time in the test log.
    @Test func loadsALargeFile() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "SplatPLYTests-\(UUID()).ply")
        defer { try? FileManager.default.removeItem(at: url) }
        let count = 200_000
        let row = SplatFixture.ply([red.with(rest: Array(repeating: 0.1, count: 45))])
        let end = row.range(of: Data("end_header\n".utf8))!.upperBound
        var data = Data(String(decoding: row[..<end], as: UTF8.self)
            .replacingOccurrences(of: "element vertex 1", with: "element vertex \(count)").utf8)
        data.reserveCapacity(data.count + count * (row.count - end))
        for _ in 0..<count { data.append(row[end...]) }
        try data.write(to: url)
        let clock = ContinuousClock()
        let start = clock.now
        let cloud = try await SplatPLY.load(url, limit: 150_000)
        print("Read \(count) splats of degree 3 in \(clock.now - start) (Debug build).")
        #expect(cloud.count == 150_000 && cloud.droppedFaint == 50_000 && cloud.degree == 3)
    }
}

private extension FixtureSplat {
    func with(rest: [Float]) -> FixtureSplat {
        var copy = self
        copy.rest = rest
        return copy
    }
}

private extension Data {
    func replacingCharacters(_ range: Range<Data.Index>, with new: Data) -> Data {
        var copy = self
        copy.replaceSubrange(range, with: new)
        return copy
    }
}
