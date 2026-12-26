import Foundation

/// A trained Gaussian splat in the layout `GaussianSplatComponent` reads: one row per splat with
/// position (3), log scale (3), quaternion w x y z (4), opacity logit (1) and the spherical
/// harmonics as RGB triplets, one triplet per coefficient.
struct SplatCloud: Sendable, Equatable {
    let count: Int
    /// Spherical harmonic degree, 0 to 3.
    let degree: Int
    let values: [Float]
    /// Splats left out because the cloud was larger than the limit. They were the faintest ones.
    let droppedFaint: Int
    /// Splats left out because a value was not finite.
    let droppedInvalid: Int
    /// True when `SplatPLY.correctTone` was already applied off the main actor during load.
    let isToneCorrected: Bool

    static let scaleOffset = 3
    static let rotationOffset = 6
    static let opacityOffset = 10
    static let harmonicsOffset = 11

    static func floatsPerSplat(degree: Int) -> Int { harmonicsOffset + 3 * (degree + 1) * (degree + 1) }
    var floatsPerSplat: Int { Self.floatsPerSplat(degree: degree) }
}

struct SplatPLYError: LocalizedError, Equatable {
    let errorDescription: String?
    init(_ message: String) { errorDescription = "splat.ply: \(message)" }
}

/// Reads the `binary_little_endian` PLY that Gaussian splat trainers write. The header's property list
/// decides where each value is, because the order and the extra columns differ between trainers.
enum SplatPLY {
    /// About 1.4 GB of buffer at degree 3. RealityKit documents a limit but not its value.
    static let defaultLimit = 6_000_000
    private static let headerLimit = 64 * 1024
    private static let propertyLimit = 512

    @concurrent
    static func load(_ url: URL, limit: Int = defaultLimit) async throws -> SplatCloud {
        try parse(Data(contentsOf: url, options: .alwaysMapped), limit: limit, correctTone: true)
    }

    static func parse(_ data: Data, limit: Int = defaultLimit, correctTone: Bool = false) throws -> SplatCloud {
        let header = try Header(data)
        guard limit > 0 else { throw SplatPLYError("the splat limit is zero.") }
        let columns = try Columns(header)
        let (rowBytes, overflow) = header.count.multipliedReportingOverflow(by: header.stride)
        guard !overflow, rowBytes <= data.count - header.bodyOffset else {
            throw SplatPLYError("the file is shorter than its \(header.count) splats.")
        }

        return try data.withUnsafeBytes { raw in
            let body = UnsafeRawBufferPointer(rebasing: raw[header.bodyOffset..<(header.bodyOffset + rowBytes)])
            var kept: [Int32] = []
            kept.reserveCapacity(header.count)
            for row in 0..<header.count where columns.isFinite(body, row: row * header.stride) {
                kept.append(Int32(row))
            }
            let invalid = header.count - kept.count
            guard !kept.isEmpty else { throw SplatPLYError("no splat has valid numbers.") }
            var faint = 0
            if kept.count > limit {
                try Task.checkCancellation()
                faint = kept.count - limit
                // The logit rises with opacity, so its order is the opacity order.
                let ranked = kept.map { (row: $0, opacity: columns.opacity.read(body, row: Int($0) * header.stride)) }
                    .sorted { $0.opacity > $1.opacity }
                kept = ranked.prefix(limit).map(\.row).sorted()
            }
            try Task.checkCancellation()
            let width = SplatCloud.floatsPerSplat(degree: columns.degree)
            let values = [Float](unsafeUninitializedCapacity: kept.count * width) { out, used in
                for (index, row) in kept.enumerated() {
                    columns.copy(body, row: Int(row) * header.stride, to: out.baseAddress! + index * width)
                }
                if correctTone {
                    Self.correctTone(out, count: kept.count, floatsPerSplat: width)
                }
                used = kept.count * width
            }
            return SplatCloud(count: kept.count, degree: columns.degree, values: values,
                              droppedFaint: faint, droppedInvalid: invalid, isToneCorrected: correctTone)
        }
    }

    /// RealityView always tone-maps, and that makes a splat darker than the photos: white shows as 213 of 255.
    /// This straight line cancels most of the curve. It was fitted to grey splats on macOS 27.3
    /// (RMS error 2 % instead of 9 %). A linear change of the colour is exact in spherical harmonics.
    static func correctTone(_ values: UnsafeMutableBufferPointer<Float>, count: Int, floatsPerSplat width: Int) {
        let gain: Float = 1.15, lift: Float = 0.02
        let harmonicZero: Float = 0.28209479
        let shift = (lift + (gain - 1) * 0.5) / harmonicZero
        for start in Swift.stride(from: 0, to: count * width, by: width) {
            for i in (start + SplatCloud.harmonicsOffset)..<(start + width) { values[i] *= gain }
            for i in 0..<3 { values[start + SplatCloud.harmonicsOffset + i] += shift }
        }
    }

    // MARK: Header

    private enum Scalar {
        case float, double, other(Int)
        var size: Int {
            switch self {
            case .float: 4
            case .double: 8
            case .other(let size): size
            }
        }
        init?(_ name: Substring) {
            switch name {
            case "float", "float32": self = .float
            case "double", "float64": self = .double
            case "char", "uchar", "int8", "uint8": self = .other(1)
            case "short", "ushort", "int16", "uint16": self = .other(2)
            case "int", "uint", "int32", "uint32": self = .other(4)
            default: return nil
            }
        }
    }

    private struct Column {
        let offset: Int
        let isDouble: Bool
        func read(_ body: UnsafeRawBufferPointer, row: Int) -> Float {
            isDouble
                ? Float(Double(bitPattern: UInt64(littleEndian: body.loadUnaligned(fromByteOffset: row + offset, as: UInt64.self))))
                : Float(bitPattern: UInt32(littleEndian: body.loadUnaligned(fromByteOffset: row + offset, as: UInt32.self)))
        }
    }

    private struct Header {
        let count: Int
        let stride: Int
        let bodyOffset: Int
        let columns: [String: (offset: Int, type: Scalar)]

        init(_ data: Data) throws {
            let head = data.prefix(SplatPLY.headerLimit)
            guard head.starts(with: Data("ply".utf8)) else { throw SplatPLYError("this is not a PLY file.") }
            guard let marker = head.range(of: Data("end_header".utf8)),
                  let newline = head[marker.upperBound...].firstIndex(of: UInt8(ascii: "\n")) else {
                throw SplatPLYError("the header has no end.")
            }
            bodyOffset = newline + 1 - data.startIndex
            let text = String(decoding: head[..<marker.lowerBound], as: UTF8.self)
            var binary = false
            var count: Int?
            var inVertex = false
            var stride = 0
            var columns: [String: (offset: Int, type: Scalar)] = [:]
            for line in text.split(whereSeparator: \.isNewline).dropFirst() {
                let words = line.split(separator: " ")
                switch words.first {
                case "format":
                    binary = words.count > 1 && words[1] == "binary_little_endian"
                case "element":
                    guard words.count == 3, let number = Int(words[2]), number >= 0 else {
                        throw SplatPLYError("a header element is malformed.")
                    }
                    inVertex = words[1] == "vertex"
                    if inVertex {
                        guard count == nil else { throw SplatPLYError("the header has two vertex elements.") }
                        guard number > 0, number <= Int(Int32.max) else { throw SplatPLYError("the splat count \(number) is not usable.") }
                        count = number
                    } else if count == nil {
                        throw SplatPLYError("the vertex element must come first.")
                    }
                case "property" where inVertex:
                    guard words.count == 3, let type = Scalar(words[1]) else {
                        throw SplatPLYError("the vertex property ‘\(line)’ is not a plain number.")
                    }
                    let name = String(words[2])
                    guard columns[name] == nil else { throw SplatPLYError("the property ‘\(name)’ appears twice.") }
                    columns[name] = (stride, type)
                    guard columns.count <= SplatPLY.propertyLimit else { throw SplatPLYError("the header has too many properties.") }
                    stride += type.size
                default: break  // comment, obj_info and the properties of later elements
                }
            }
            guard binary else { throw SplatPLYError("only binary little-endian files are supported.") }
            guard let count else { throw SplatPLYError("the header has no vertex element.") }
            self.count = count
            self.stride = stride
            self.columns = columns
        }
    }

    private struct Columns {
        /// Position, scale, rotation and opacity in output order.
        let fixed: [Column]
        /// Spherical harmonics in output order: red, green, blue of each coefficient.
        let harmonics: [Column]
        let degree: Int
        let opacity: Column

        init(_ header: Header) throws {
            func column(_ name: String) throws -> Column {
                guard let found = header.columns[name] else { throw SplatPLYError("the property ‘\(name)’ is missing.") }
                switch found.type {
                case .float: return Column(offset: found.offset, isDouble: false)
                case .double: return Column(offset: found.offset, isDouble: true)
                case .other: throw SplatPLYError("the property ‘\(name)’ is not a floating-point number.")
                }
            }
            opacity = try column("opacity")
            fixed = try ["x", "y", "z", "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"].map(column) + [opacity]
            let rest = header.columns.keys.count { $0.hasPrefix("f_rest_") }
            guard let degree = [0: 0, 9: 1, 24: 2, 45: 3][rest] else {
                throw SplatPLYError("\(rest) f_rest properties do not match a spherical harmonic degree from 0 to 3.")
            }
            self.degree = degree
            // The file stores all red coefficients, then green, then blue. RealityKit reads RGB triplets.
            let perChannel = rest / 3
            harmonics = try (0..<3).map { try column("f_dc_\($0)") }
                + (0..<perChannel).flatMap { k in try (0..<3).map { try column("f_rest_\($0 * perChannel + k)") } }
        }

        func isFinite(_ body: UnsafeRawBufferPointer, row: Int) -> Bool {
            fixed.allSatisfy { $0.read(body, row: row).isFinite } && harmonics.allSatisfy { $0.read(body, row: row).isFinite }
        }

        func copy(_ body: UnsafeRawBufferPointer, row: Int, to out: UnsafeMutablePointer<Float>) {
            for (index, column) in fixed.enumerated() { (out + index).initialize(to: column.read(body, row: row)) }
            for (index, column) in harmonics.enumerated() {
                (out + SplatCloud.harmonicsOffset + index).initialize(to: column.read(body, row: row))
            }
            // Trainers do not normalize the quaternion.
            let rotation = out + SplatCloud.rotationOffset
            let length = (0..<4).reduce(Float(0)) { $0 + rotation[$1] * rotation[$1] }.squareRoot()
            if length > 1e-12, length.isFinite {
                for i in 0..<4 { rotation[i] /= length }
            } else {
                rotation[0] = 1
                for i in 1..<4 { rotation[i] = 0 }
            }
        }
    }
}
