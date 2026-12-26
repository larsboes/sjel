import CoreGraphics
import Foundation
import Testing
import Spatial
import SwiftUI
@testable import Sjel

@MainActor
struct RoomFloorPlanSnapshotTests {
    @Test static func main() {
        let room = RoomGeometry(
            widthCM: 420,
            depthCM: 340,
            doorCount: 1,
            wallCount: 4,
            wallSegments: [
                FloorPlanSegment(id: "w1", kind: .wall, x1: -2.1, z1: -1.7, x2: 2.1, z2: -1.7),
                FloorPlanSegment(id: "w2", kind: .wall, x1: 2.1, z1: -1.7, x2: 2.1, z2: 1.7),
                FloorPlanSegment(id: "w3", kind: .wall, x1: 2.1, z1: 1.7, x2: -2.1, z2: 1.7),
                FloorPlanSegment(id: "w4", kind: .wall, x1: -2.1, z1: 1.7, x2: -2.1, z2: -1.7)
            ],
            doorSegments: [
                FloorPlanSegment(id: "d1", kind: .door, x1: -0.4, z1: 1.7, x2: 0.5, z2: 1.7)
            ],
            windowSegments: [
                FloorPlanSegment(id: "win1", kind: .window, x1: -1.0, z1: -1.7, x2: 1.0, z2: -1.7)
            ]
        )

        let preview = RoomClearanceEvaluator.placementPreview(
            id: "desk",
            name: "Desk",
            widthCM: 140,
            depthCM: 70,
            heightCM: 74,
            in: room
        )

        var offsetX = 0.0
        var offsetZ = 0.0
        let bindingX = Binding(get: { offsetX }, set: { offsetX = $0 })
        let bindingZ = Binding(get: { offsetZ }, set: { offsetZ = $0 })

        let plainDark = render(
            RoomFloorPlanView(room: room, objects: [], placementOffsetX: bindingX, placementOffsetZ: bindingZ),
            scheme: .dark
        )
        let withBoxDark = render(
            RoomFloorPlanView(room: room, objects: [], placementPreview: preview, placementOffsetX: bindingX, placementOffsetZ: bindingZ),
            scheme: .dark
        )
        let plainLight = render(
            RoomFloorPlanView(room: room, objects: [], placementOffsetX: bindingX, placementOffsetZ: bindingZ),
            scheme: .light
        )

        let plainStats = pixelStats(plainDark)
        let boxStats = pixelStats(withBoxDark)
        let lightStats = pixelStats(plainLight)

        #expect(plainStats.distinctSamples > 10, "Dark floor plan rendered blank")
        #expect(boxStats.distinctSamples > 10, "Floor plan with placement box rendered blank")
        #expect(lightStats.distinctSamples > 10, "Light floor plan rendered blank")
        #expect(plainStats.checksum != boxStats.checksum, "Placement preview box did not visually change floor plan render")
        #expect(plainStats.checksum != lightStats.checksum, "Light and dark floor plan renders should differ")

        print("Passed RoomFloorPlanSnapshotTests (3 renders verified).")
    }

    private static func render<V: View>(_ view: V, scheme: ColorScheme) -> CGImage {
        let renderer = ImageRenderer(
            content: view
                .frame(width: 600, height: 420)
                .background(scheme == .dark ? Color.black : Color.white)
                .environment(\.colorScheme, scheme)
        )
        renderer.scale = 1.0
        guard let image = renderer.cgImage else {
            fatalError("ImageRenderer returned nil CGImage")
        }
        return image
    }

    private static func pixelStats(_ image: CGImage) -> (distinctSamples: Int, checksum: UInt64) {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let ctx = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            fatalError("Failed to create CGContext")
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var colors = Set<UInt32>()
        var hash: UInt64 = 14695981039346656037
        for i in stride(from: 0, to: buffer.count, by: 16) {
            let packed = (UInt32(buffer[i]) << 24) | (UInt32(buffer[i + 1]) << 16) | (UInt32(buffer[i + 2]) << 8) | UInt32(buffer[i + 3])
            colors.insert(packed)
            hash ^= UInt64(packed)
            hash &*= 1099511628211
        }
        return (colors.count, hash)
    }
}
