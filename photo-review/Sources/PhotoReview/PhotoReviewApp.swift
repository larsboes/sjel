import AppKit
import PhotoReviewKit
import SwiftUI

@main enum Launcher {
    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.first == "--dry-run" else {
            PhotoReviewApp.main()
            return
        }
        guard args == ["--dry-run"] || args == ["--dry-run", "--request-access"] else {
            FileHandle.standardError.write(Data("Usage: PhotoReview --dry-run [--request-access]\n".utf8))
            exit(EXIT_FAILURE)
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task {
            do {
                let result = try await ReviewDryRun.run(requestAccess: args.contains("--request-access"))
                let s = result.summary
                print(result.url.path)
                print("\(s.reviewed)/\(s.selected) loaded, \(s.missingPreviews) missing previews, \(s.comparisonGroups) comparison groups, \(s.keeperHints) keeper hints, \(s.referenceCandidates) reference candidates, \(s.qualityChecks) quality checks, \(s.videos) videos, \(s.livePhotos) Live Photos")
                exit(EXIT_SUCCESS)
            } catch {
                print("Dry run failed: \(error.localizedDescription)")
                exit(EXIT_FAILURE)
            }
        }
        NSApplication.shared.run()
    }
}

struct PhotoReviewApp: App {
    var body: some Scene {
        Window("Photo Review", id: "review") { ReviewWindow { _ in EmptyView() } }
            .defaultSize(width: 990, height: 780)
    }
}
