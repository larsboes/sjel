import Foundation
import SjelKit
import SwiftUI

public struct MacHealth: Decodable, Sendable {
    #if os(macOS)
    public static let endpoint = URL(string: "http://127.0.0.1:19842/mac.json")
    #else
    public static let endpoint = HomelabConfig.current.macURL
    #endif

    let generated: Date
    let thermal: String
    let cpuC, gpuC, cpuActivePct, gpuActivePct, chipW, memoryPressurePct, swapMib: Double?
    let load1: Double
    let logicalCpus: Int?
    let fanRpm: [Int]

    static func decode(_ data: Data, now: Date = .now) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .secondsSince1970
        let reading = try decoder.decode(Self.self, from: data)
        guard abs(now.timeIntervalSince(reading.generated)) < 120 else { throw URLError(.badServerResponse) }
        return reading
    }

    /// Nil while the Mac is cool enough.
    var warningTint: Color? {
        switch thermal {
        case "serious": .orange
        case "critical": .red
        default: nil
        }
    }

    var summary: String {
        let state = switch thermal {
        case "nominal": "All fine"
        case "fair": "Warm"
        case "serious": "Hot"
        case "critical": "Too hot"
        default: "State unknown"
        }
        return ([state] + [cpuC.map { "\(Self.number($0)) °C" }].compactMap(\.self)).joined(separator: " · ")
    }

    var figures: [(title: String, value: String)] {
        let all: [(String, String?)] = [
            ("Processor", cpuActivePct.map { "\(Self.number($0)) %" }),
            ("Temperature", cpuC.map { "\(Self.number($0)) °C" }),
            ("Graphics", gpuActivePct.map { "\(Self.number($0)) %" }),
            ("Memory pressure", memoryPressurePct.map { "\(Self.number($0)) %" }),
            ("Power", chipW.map { "\(Self.number($0)) W" }),
            ("Swap", swapMib.flatMap { $0 > 0 ? "\(Self.number($0)) MiB" : nil }),
            ("Fans", fanRpm.contains { $0 > 0 } ? fanRpm.map(String.init).joined(separator: " / ") + " rpm" : nil),
        ]
        return all.compactMap { title, value in value.map { (title, $0) } }
    }

    private static func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0))) }
}

struct MacDetails: View {
    let health: MacHealth?

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            if let health {
                MachineFigures(figures: health.figures)
                Text("Sampled \(health.generated, format: .relative(presentation: .named))").font(.footnote).foregroundStyle(SjelText.secondary)
                if health.cpuC == nil { Text("No temperature reading. Check macmon on the Mac.").foregroundStyle(SjelText.secondary) }
            } else {
                Text("No current reading. The Mac may be asleep or offline.").foregroundStyle(SjelText.secondary)
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("sjel.homelab.mac")
    }
}
