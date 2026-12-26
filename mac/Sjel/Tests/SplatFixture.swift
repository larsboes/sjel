import Foundation
@testable import Sjel

/// One splat of a synthetic PLY file, in the terms a person thinks in.
struct FixtureSplat {
    var position: SIMD3<Float>
    var color: SIMD3<Float>
    var radius: SIMD3<Float> = [0.06, 0.05, 0.055]
    /// Opacity logit.
    var opacity: Float = 6
    /// w x y z
    var rotation: SIMD4<Float> = [1, 0, 0, 0]
    /// Degree 1 and higher, in the file's order: all red, then green, then blue.
    var rest: [Float] = []
}

enum SplatFixture {
    static let harmonicZero: Float = 0.28209479

    /// Writes the file as trainers do. `shuffled` changes the property order and adds columns that Sjel ignores.
    static func ply(_ splats: [FixtureSplat], shuffled: Bool = false) -> Data {
        let restCount = splats.first?.rest.count ?? 0
        var names = ["x", "y", "z", "nx", "ny", "nz", "f_dc_0", "f_dc_1", "f_dc_2"]
            + (0..<restCount).map { "f_rest_\($0)" }
            + ["opacity", "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"]
        if shuffled { names = ["red"] + names.reversed() }
        var data = Data(("ply\nformat binary_little_endian 1.0\ncomment synthetic\nelement vertex \(splats.count)\n"
            + names.map { $0 == "red" ? "property uchar red\n" : "property float \($0)\n" }.joined() + "end_header\n").utf8)
        for splat in splats {
            var values: [String: Float] = ["x": splat.position.x, "y": splat.position.y, "z": splat.position.z,
                                           "opacity": splat.opacity]
            for i in 0..<3 {
                values["f_dc_\(i)"] = (splat.color[i] - 0.5) / harmonicZero
                values["scale_\(i)"] = log(splat.radius[i])
            }
            for i in 0..<4 { values["rot_\(i)"] = splat.rotation[i] }
            for i in 0..<restCount { values["f_rest_\(i)"] = splat.rest[i] }
            for name in names {
                if name == "red" { data.append(7); continue }
                withUnsafeBytes(of: (values[name] ?? 0).bitPattern.littleEndian) { data.append(contentsOf: $0) }
            }
        }
        return data
    }
}
