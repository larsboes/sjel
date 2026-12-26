import Foundation

/// The private places and the road section of Travel, from `~/.config/sjel/apps.json`, section `transit`
/// (example: `apps.example.json`). `deploy.py` puts the file into this app's Info.plist.
struct TransitConfig: Equatable, Sendable {
    /// A short name that the search accepts for a station.
    struct Place: Decodable, Equatable, Sendable {
        let label: String
        let station: String
    }

    /// The motorway section whose closure slows the buses.
    struct Road: Decodable, Equatable, Sendable {
        let highway: String
        let section: String
        /// Lowercase words that name the section in a closure's title.
        let closureKeywords: [String]

        var name: String { "\(highway) \(section)" }
        var closures: URL? {
            URL(string: "https://verkehr.autobahn.de/o/autobahn/")?.appending(path: "\(highway)/services/closure")
        }
    }

    /// The first place starts as the origin, the second as the destination.
    var places: [Place] = []
    var road: Road?

    static let setupHint = "No places are set up. Add them to ~/.config/sjel/apps.json on the Mac, then install Sjel again."

    /// Empty in a build without the file, as in the tests.
    static let current = TransitConfig(from: (Bundle.main.object(forInfoDictionaryKey: "SjelConfig") as? String)
        .flatMap { Data(base64Encoded: $0) })

    init(from data: Data?) {
        struct File: Decodable {
            struct Transit: Decodable {
                var places: [Place]?
                var road: Road?
            }
            var transit: Transit?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let transit = data.flatMap { try? decoder.decode(File.self, from: $0) }?.transit
        places = transit?.places ?? []
        road = transit?.road
    }

    func station(for query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return places.first { $0.label.caseInsensitiveCompare(trimmed) == .orderedSame }?.station ?? trimmed
    }
}
