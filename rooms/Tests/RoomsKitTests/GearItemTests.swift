import Foundation
import RoomsKit
import SjelKit
import Testing

struct GearItemTests {
    private static func item(_ name: String, status: String = "owned", _ width: Int?, _ depth: Int?, _ height: Int? = nil,
                             scanObject: String? = nil) -> GearItem {
        let sizes = ["width_cm": width, "depth_cm": depth, "height_cm": height].compactMapValues { $0.map(RecordValue.whole) }
        return sampleItem(name, sizes.merging(["status": .text(status), "scan_object": .text(scanObject ?? "")]) { $1 })
    }

    @Test func matcherProposesOwnedUnlinkedItemsBestFirst() {
        let bed = ScanObject(id: "Bed0", category: "Bed", confidence: "low", dimensions_m: [1.55, 0.58, 2.04])
        let items = [
            Self.item("Desk frame", 160, 80),
            Self.item("Wished bed", status: "wishlist", 150, 205),
            Self.item("Bed white", 140, 210, 40),
            Self.item("Linked bed", 155, 204, scanObject: "Flat/2026-09-23/Bed0"),
            Self.item("Bed without size", nil, nil),
        ]
        let matches = RoomObjectMatcher.suggestions(for: bed, items: items)
        #expect(matches.map(\.item.name) == ["Bed white", "Desk frame"] && matches[0].categoryHint)
        #expect(matches[0].differenceCM == 15 + 6 + 9)
        #expect(RoomObjectMatcher.suggestions(for: bed, items: items, limit: 1).count == 1)

        let oven = ScanObject(id: "Oven0", category: "Oven", confidence: "low", dimensions_m: [0.6, 0.9, 0.6])
        #expect(RoomObjectMatcher.suggestions(for: oven, items: items).isEmpty, "fittings get no suggestions")
    }

    @Test func anItemGetsItsNewestFiles() throws {
        let vault = FileManager.default.temporaryDirectory.appending(path: "GearItemTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: vault) }
        let assets = vault.appending(path: "Atlas/Items/Assets/Lamp")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        for name in ["Lamp 2026-01-01.usdz", "Lamp 2026-02-01.usdz", "Lamp 2026-01-01.jpg", "Lamp 2026-03-01 doc.pdf"] {
            try Data("x".utf8).write(to: assets.appending(path: name))
        }
        let records = ["Bed", "Lamp"].map { SharedRecord(id: $0, name: $0, revision: "1") }
        let items = GearItem.all(records, vault: vault)
        #expect(items.map { $0.modelURL?.lastPathComponent } == [nil, "Lamp 2026-02-01.usdz"])
        #expect(items.map { $0.photoURL?.lastPathComponent } == [nil, "Lamp 2026-01-01.jpg"])
        #expect(GearItem.all(records, vault: nil).map(\.name) == ["Bed", "Lamp"], "The items show without the vault")
    }

    /// A second scan of one day has a number. A plain text order would put it before the first one.
    @Test func theLastScanOfADayIsTheNewest() throws {
        let vault = URL.temporaryDirectory.appending(path: "gear-\(UUID())"), folder = vault.appending(path: "Atlas/Items/Assets/Lamp")
        defer { try? FileManager.default.removeItem(at: vault) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = SharedRecord(id: "lamp", name: "Lamp", revision: "1")
        for name in ["Lamp 2026-02-01.usdz", "Lamp 2026-02-01 2.usdz", "Lamp 2026-02-01 10.usdz", "Lamp 2026-02-02.usdz"] {
            try Data().write(to: folder.appending(path: name))
            #expect(GearItem.all([record], vault: vault).first?.modelURL?.lastPathComponent == name)
        }
    }

    @Test func frontmatterReadsTopLevelKeysAndKeepsTheBodyOnChange() {
        let text = "---\ntype: \"item\"\ntags:\n  - nested: x\n- list: y\n\nlink: \"[[A: B]]\"\n---\n\nbody: z\n---\n"
        #expect(Frontmatter.fields(text) == ["type": "item", "tags": "", "link": "[[A: B]]"])
        #expect(Frontmatter.fields("# No frontmatter") == nil)
        #expect(Frontmatter.setting(["type": nil, "size": "M"], in: text)
            == "---\ntags:\n  - nested: x\n- list: y\n\nlink: \"[[A: B]]\"\nsize: \"M\"\n---\n\nbody: z\n---\n")
    }

    @Test(arguments: [#"15""#, #"C:\temp\new"#, #"a literal \n"#, "two\nlines", #"\"#, #""quoted""#, "Größe 🧦", "GS1\u{1D}10"])
    func repeatedEditsKeepTheValue(_ value: String) throws {
        var text = "---\ntype: item\n---\nbody\n"
        for _ in 0..<3 {
            let current = Frontmatter.fields(text)?["size"] ?? value
            text = try #require(Frontmatter.setting(["size": current], in: text))
            #expect(Frontmatter.fields(text)?["size"] == value)
        }
    }

    @Test func onlyValidQuotedScalarsAreDecoded() {
        let text = #"""
        ---
        plain: C:\new "x\"y"
        list: ["a\"b", "c"]
        broken: "50 \% wool"
        two: "a" and "b"
        ---

        """#
        #expect(Frontmatter.fields(text) == [
            "plain": #"C:\new "x\"y""#, "list": #"["a\"b", "c"]"#, "broken": #"50 \% wool"#, "two": #"a" and "b"#,
        ])
    }

    @Test func emptyFrontmatterReadsAndTakesAKey() {
        #expect(Frontmatter.fields("---\n---\nbody\n") == [:])
        #expect(Frontmatter.setting(["size": "M"], in: "---\n---\nbody\n") == "---\nsize: \"M\"\n---\nbody\n")
    }
}
