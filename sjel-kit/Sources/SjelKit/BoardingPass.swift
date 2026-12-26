import Foundation
import UniformTypeIdentifiers

/// Reads an airline boarding pass (`.pkpass`) and refreshes it from the airline's pass web service.
///
/// Sjel can't read Wallet: `PKPassLibrary` returns only passes signed with the app's own pass type ID.
/// You share the pass to Sjel instead. Sjel reads Apple's semantic tags (flight, airports,
/// scheduled and current times, gate) and falls back to the IATA BCBP barcode.
/// The pass file holds an authentication token, so it stays in the app container, never in the vault.
public enum BoardingPass {
    public static let contentType = UTType("com.apple.pkpass") ?? .data

    public struct Info: Equatable, Sendable {
        public var flightCode: String
        public var origin: String
        public var destination: String
        public var scheduledDeparture: String?
        public var scheduledArrival: String?
        public var currentDeparture: Date?
        public var currentArrival: Date?
        public var gate: String?
        public var seat: String?
        public var bookingRef: String?
        /// Apple's `transitStatus`, for example "On Time", "Delayed", "Cancelled".
        public var status: String?
        public var passTypeIdentifier: String?
        public var serialNumber: String?
        public var webServiceURL: URL?
        public var authenticationToken: String?

        public init(flightCode: String, origin: String, destination: String) {
            self.flightCode = flightCode
            self.origin = origin
            self.destination = destination
        }
    }

    public enum PassError: LocalizedError {
        case unreadable, noFlight
        public var errorDescription: String? {
            switch self {
            case .unreadable: "This file is not a readable boarding pass."
            case .noFlight: "The pass has no flight number and airports."
            }
        }
    }

    public static func parse(pkpass: Data) throws -> Info {
        guard let json = Zip.entry(named: "pass.json", in: pkpass),
              let pass = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw PassError.unreadable
        }
        return try parse(passJSON: pass)
    }

    public static func parse(passJSON pass: [String: Any]) throws -> Info {
        let semantics = pass["semantics"] as? [String: Any] ?? [:]
        let barcode = ((pass["barcodes"] as? [[String: Any]])?.first ?? pass["barcode"] as? [String: Any])?["message"] as? String
        let bcbp = barcode.flatMap(BCBP.init)

        let flightCode = (semantics["flightCode"] as? String).map(formatFlightCode)
            ?? (semantics["airlineCode"] as? String).flatMap { airline in
                (semantics["flightNumber"] as? Int).map { "\(airline) \($0)" }
            }
            ?? bcbp.map { "\($0.carrier) \($0.flightNumber)" }
        let origin = airport(name: semantics["departureAirportName"], code: semantics["departureAirportCode"]) ?? bcbp?.from
        let destination = airport(name: semantics["destinationAirportName"], code: semantics["destinationAirportCode"]) ?? bcbp?.to
        guard let flightCode, let origin, let destination else { throw PassError.noFlight }

        let seats = semantics["seats"] as? [[String: Any]]
        let relevant = pass["relevantDate"] as? String
        var info = Info(flightCode: flightCode, origin: origin, destination: destination)
        info.scheduledDeparture = (semantics["originalDepartureDate"] as? String) ?? (semantics["currentDepartureDate"] as? String) ?? relevant
        info.scheduledArrival = (semantics["originalArrivalDate"] as? String) ?? (semantics["currentArrivalDate"] as? String)
        info.currentDeparture = (semantics["currentDepartureDate"] as? String).flatMap(TripDate.parse)
        info.currentArrival = (semantics["currentArrivalDate"] as? String).flatMap(TripDate.parse)
        info.gate = semantics["departureGate"] as? String
        info.seat = (seats?.first?["seatNumber"] as? String) ?? bcbp?.seat
        info.bookingRef = (semantics["confirmationNumber"] as? String) ?? bcbp?.pnr
        info.status = semantics["transitStatus"] as? String
        info.passTypeIdentifier = pass["passTypeIdentifier"] as? String
        info.serialNumber = pass["serialNumber"] as? String
        info.webServiceURL = (pass["webServiceURL"] as? String).flatMap(URL.init(string:))
        info.authenticationToken = pass["authenticationToken"] as? String
        return info
    }

    /// `ZZ101` → `ZZ 101`, the form trip notes use.
    public static func formatFlightCode(_ raw: String) -> String {
        let compact = raw.replacingOccurrences(of: " ", with: "").uppercased()
        guard compact.count > 2 else { return compact }
        let airline = compact.prefix(2)
        let number = compact.dropFirst(2).drop { $0 == "0" }
        return "\(airline) \(number.isEmpty ? "0" : number)"
    }

    private static func airport(name: Any?, code: Any?) -> String? {
        let name = (name as? String)?.trimmingCharacters(in: .whitespaces)
        let code = (code as? String)?.trimmingCharacters(in: .whitespaces)
        switch (name?.isEmpty == false ? name : nil, code?.isEmpty == false ? code : nil) {
        case let (name?, code?): return "\(name) (\(code))"
        case let (name?, nil): return name
        case let (nil, code?): return code
        default: return nil
        }
    }

    /// The fixed-width IATA Bar Coded Boarding Pass fields of the first leg (Resolution 792).
    public struct BCBP: Equatable {
        public let pnr: String
        public let from: String
        public let to: String
        public let carrier: String
        public let flightNumber: String
        public let seat: String?

        public init?(_ message: String) {
            let chars = Array(message)
            guard chars.count >= 52, chars[0] == "M" else { return nil }
            func field(_ start: Int, _ length: Int) -> String {
                String(chars[start..<start + length]).trimmingCharacters(in: .whitespaces)
            }
            pnr = field(23, 7)
            from = field(30, 3)
            to = field(33, 3)
            carrier = field(36, 3)
            let number = field(39, 5).drop { $0 == "0" }
            flightNumber = number.isEmpty ? "0" : String(number)
            let rawSeat = field(48, 4).drop { $0 == "0" }
            seat = rawSeat.isEmpty ? nil : String(rawSeat)
            guard from.count == 3, to.count == 3, !carrier.isEmpty else { return nil }
        }
    }
}

/// Stores imported passes in Application Support and asks the airline for the current version.
public enum BoardingPassStore {
    private static var folder: URL {
        #if os(macOS)
        URL.applicationSupportDirectory.appending(path: "Sjel/Passes", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "Passes", directoryHint: .isDirectory)
        #endif
    }

    private static func key(code: String, departs: Date) -> String {
        let stamp = Int(departs.timeIntervalSince1970 / 60)
        return "\(code.replacingOccurrences(of: " ", with: ""))_\(stamp).pkpass"
    }

    public static func save(_ data: Data, info: Info) throws {
        guard let departs = info.scheduledDeparture.flatMap(TripDate.parse) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: key(code: info.flightCode, departs: departs)), options: [.atomic, .completeFileProtection])
    }

    public typealias Info = BoardingPass.Info

    /// The stored pass for this leg: same flight number, departure within a day.
    private static func storedPass(for leg: BookedLeg) -> URL? {
        let prefix = leg.code.replacingOccurrences(of: " ", with: "") + "_"
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .compactMap { url -> (URL, Double)? in
                let name = url.deletingPathExtension().lastPathComponent
                guard name.hasPrefix(prefix), let minutes = Double(name.dropFirst(prefix.count)) else { return nil }
                return (url, abs(minutes * 60 - leg.departs.timeIntervalSince1970))
            }
            .filter { $0.1 < 24 * 3600 }
            .min { $0.1 < $1.1 }?.0
    }

    public static func hasPass(for leg: BookedLeg) -> Bool { storedPass(for: leg) != nil }

    /// Live status from the airline's pass web service, else from the stored pass, else nil.
    public static func liveStatus(for leg: BookedLeg) async -> BookedLegLiveStatus? {
        guard let url = storedPass(for: leg), let data = try? Data(contentsOf: url),
              var info = try? BoardingPass.parse(pkpass: data) else { return nil }
        var fetched = false
        if let fresh = await fetchLatest(info), let freshInfo = try? BoardingPass.parse(pkpass: fresh) {
            try? fresh.write(to: url, options: [.atomic, .completeFileProtection])
            info = freshInfo
            fetched = true
        }
        return status(leg: leg, info: info, live: fetched)
    }

    public static func status(leg: BookedLeg, info: Info, live: Bool) -> BookedLegLiveStatus {
        let expected = info.currentArrival
            ?? info.currentDeparture.map { $0.addingTimeInterval(leg.arrives.timeIntervalSince(leg.departs)) }
            ?? leg.arrives
        let delay = max(0, Int((expected.timeIntervalSince(leg.arrives) / 60).rounded()))
        let cancelled = info.status?.localizedCaseInsensitiveContains("cancel") == true
        return BookedLegLiveStatus(
            code: leg.code,
            delayMin: delay,
            cancelled: cancelled,
            platform: info.gate,
            platformChanged: false,
            zugbindungLifted: false,
            expectedArrival: expected,
            note: info.status,
            isLive: live
        )
    }

    /// Apple's pass web service protocol: the same request Wallet sends after a push.
    private static func fetchLatest(_ info: Info) async -> Data? {
        guard let base = info.webServiceURL, let type = info.passTypeIdentifier,
              let serial = info.serialNumber, let token = info.authenticationToken else { return nil }
        var request = URLRequest(url: base.appending(path: "v1/passes").appending(path: type).appending(path: serial))
        request.setValue("ApplePass \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}

/// The smallest ZIP reader a `.pkpass` needs: the central directory, stored and deflated entries.
enum Zip {
    static func entry(named name: String, in data: Data) -> Data? {
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { i + 1 < bytes.count ? Int(bytes[i]) | Int(bytes[i + 1]) << 8 : 0 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard bytes.count >= 22 else { return nil }
        var eocd = bytes.count - 22
        while eocd >= 0 && u32(eocd) != 0x0605_4B50 { eocd -= 1 }
        guard eocd >= 0 else { return nil }
        var cursor = u32(eocd + 16)
        for _ in 0..<u16(eocd + 10) {
            guard u32(cursor) == 0x0201_4B50 else { return nil }
            let method = u16(cursor + 10)
            let compressedSize = u32(cursor + 20)
            let nameLength = u16(cursor + 28)
            let next = cursor + 46 + nameLength + u16(cursor + 30) + u16(cursor + 32)
            let entryName = String(decoding: bytes[(cursor + 46)..<min(cursor + 46 + nameLength, bytes.count)], as: UTF8.self)
            if entryName == name {
                let local = u32(cursor + 42)
                guard u32(local) == 0x0403_4B50 else { return nil }
                let start = local + 30 + u16(local + 26) + u16(local + 28)
                guard start + compressedSize <= bytes.count else { return nil }
                let payload = Data(bytes[start..<start + compressedSize])
                switch method {
                case 0: return payload
                // NSData's zlib algorithm is raw DEFLATE (RFC 1951), the ZIP method 8 format.
                case 8: return try? (payload as NSData).decompressed(using: .zlib) as Data
                default: return nil
                }
            }
            cursor = next
        }
        return nil
    }
}
