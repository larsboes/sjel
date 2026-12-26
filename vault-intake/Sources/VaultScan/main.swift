import Foundation
import VaultIntakeKit

do {
    let searchable = CommandLine.arguments.dropFirst().elementsEqual(["--searchable"])
    let pages = CommandLine.arguments.dropFirst().elementsEqual(["--pages"])
    guard searchable || pages || CommandLine.arguments.count == 1 else { throw PDFIntake.Failure.invalidPDF }
    let limit = searchable ? PDFIntake.maxBytes : 2 * 1024 * 1024
    var input = Data()
    while let part = try FileHandle.standardInput.read(upToCount: 64 * 1024), !part.isEmpty {
        guard input.count + part.count <= limit else { throw PDFIntake.Failure.tooLarge }
        input.append(part)
    }
    if searchable {
        try FileHandle.standardOutput.write(contentsOf: PDFIntake.searchableCopy(of: input))
    } else if pages {
        let request = try JSONDecoder().decode(PDFPageOverlap.Request.self, from: input)
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(PDFPageOverlap.analyze(request)))
    } else {
        let request = try JSONDecoder().decode(ScanReview.Request.self, from: input)
        let result = try await ScanReview.analyze(request)
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(result))
    }
} catch {
    try? FileHandle.standardError.write(contentsOf: Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
