import Foundation
import Testing
@testable import Sjel

enum AgentsProfileTests {
    /// The JSON shape of agent-config's `prompt/prompt profile --json`.
    @Test static func decodesPromptProfileOutput() throws {
        let json = """
        {"path": "/p/profile.md", "text": "## About me\\n", "reviewed": null, "days": null, "review_days": 90, "due": true}
        """
        let review = try JSONDecoder().decode(ProfileReview.self, from: Data(json.utf8))
        #expect(review.due)
        #expect(review.reviewed == nil)
        #expect(review.reviewDays == 90)
        #expect(review.text == "## About me\n")
    }
}
