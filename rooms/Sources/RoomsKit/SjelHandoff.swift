import Foundation

/// Shared Handoff contract between Sjel for Mac and Sjel for iPhone.
public enum SjelHandoff {
    public static let activityType = "io.github.larsboes.sjel.handoff"
    public static let destinationKey = "destination"
    public static let soundscapeModeKey = "soundscapeMode"

    public enum Destination: String, Sendable, Equatable {
        case today
        case soundscape
        case rooms
        case vault
        case reflect
        case calendar
        case transit
        case photos
        case bike
    }

    public static func makeUserInfo(destination: Destination, soundscapeMode: String? = nil) -> [String: String] {
        var info: [String: String] = [destinationKey: destination.rawValue]
        if let soundscapeMode, !soundscapeMode.isEmpty {
            info[soundscapeModeKey] = soundscapeMode
        }
        return info
    }

    public static func destination(from userInfo: [AnyHashable: Any]?) -> Destination? {
        guard let raw = userInfo?[destinationKey] as? String else { return nil }
        return Destination(rawValue: raw)
    }

    public static func soundscapeMode(from userInfo: [AnyHashable: Any]?) -> String? {
        userInfo?[soundscapeModeKey] as? String
    }
}
