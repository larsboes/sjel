import Foundation

struct AlbumPlan: Equatable, Sendable {
    struct Album: Equatable, Sendable {
        let title: String
        let assetIDs: [String]
    }

    let albums: [Album]

    init(keep: (title: String, ids: [String]), hold: (title: String, ids: [String]),
         discard: (title: String, ids: [String]) = ("", [])) throws {
        var albums: [Album] = []
        var ids: Set<String> = []
        for draft in [keep, hold, discard] where !draft.ids.isEmpty {
            let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...100).contains(title.count), title.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw AlbumPlanError.invalidTitle
            }
            guard !albums.contains(where: { Self.sameTitle($0.title, title) }) else {
                throw AlbumPlanError.duplicateTitle
            }
            for id in draft.ids {
                guard !id.isEmpty, ids.insert(id).inserted else { throw AlbumPlanError.invalidSelection }
            }
            albums.append(Album(title: title, assetIDs: draft.ids))
        }
        guard !albums.isEmpty else { throw AlbumPlanError.invalidSelection }
        self.albums = albums
    }

    func validateNoExistingTitles(_ titles: [String]) throws {
        if let duplicate = albums.first(where: { album in
            titles.contains(where: { Self.sameTitle($0, album.title) })
        }) {
            throw AlbumPlanError.existingAlbum(duplicate.title)
        }
    }

    private static func sameTitle(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }
}

enum AlbumPlanError: LocalizedError, Equatable {
    case invalidTitle, duplicateTitle, invalidSelection, accessLost, assetUnavailable
    case existingAlbum(String)

    var errorDescription: String? {
        switch self {
        case .invalidTitle: "Enter a title of 1–100 characters for each album."
        case .duplicateTitle: "Give each album a different name."
        case .invalidSelection: "The selection is empty or inconsistent. Rescan and mark the items again."
        case .accessLost: "Photos access is no longer available. Check System Settings → Privacy & Security → Photos."
        case .assetUnavailable: "At least one selected item is no longer available. No albums were created. Rescan and try again."
        case .existingAlbum(let title): "An album named “\(title)” already exists. Choose a different name; existing albums aren't changed."
        }
    }
}
