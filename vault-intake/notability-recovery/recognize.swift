import Foundation
import Vision

struct Line: Codable {
    var text: String
    var confidence: Float
    var x: Double
    var y: Double
}
struct Result: Codable {
    var image: String
    var lines: [Line]
    var error: String?
}
let encoder = JSONEncoder()
for path in CommandLine.arguments.dropFirst() {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["de-DE", "en-US"]
    request.usesLanguageCorrection = true
    var result = Result(image: path, lines: [])
    do {
        try VNImageRequestHandler(url: URL(fileURLWithPath: path)).perform([request])
        result.lines = (request.results ?? []).compactMap { item -> Line? in
            guard let best = item.topCandidates(1).first else { return nil }
            return Line(text: best.string, confidence: best.confidence, x: item.boundingBox.minX, y: item.boundingBox.midY)
        }
    } catch {
        result.error = String(describing: error)
    }
    print(String(decoding: try encoder.encode(result), as: UTF8.self))
}
