import AVFoundation
import PhotosUI

@MainActor enum ReviewMotion {
    case video(AVPlayer)
    case live(PHLivePhoto)

    static func load(_ shot: Shot, allowDownload: Bool,
                     video: (String, Bool) async -> AVPlayerItem? = loadVideoPlayerItem,
                     live: (String, Bool) async -> PHLivePhoto? = loadLivePhoto) async -> Self? {
        switch shot.kind {
        case .video:
            guard let item = await video(shot.id, allowDownload), !Task.isCancelled else { return nil }
            return .video(AVPlayer(playerItem: item))
        case .live:
            guard let photo = await live(shot.id, allowDownload), !Task.isCancelled else { return nil }
            return .live(photo)
        default:
            return nil
        }
    }

    func pause() {
        if case .video(let player) = self { player.pause() }
    }

    static func present(_ photo: PHLivePhoto, in view: PHLivePhotoView) {
        guard view.livePhoto !== photo else { return }
        view.livePhoto = photo
        view.startPlayback(with: .hint)
    }
}
