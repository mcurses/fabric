import Foundation
import ImageIO
import Vision

struct ScreenText: Encodable {
    let text: String
    let confidence: Float
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

guard CommandLine.arguments.count == 2,
      let imageSource = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
    FileHandle.standardError.write(Data("Expected one readable screenshot file.\n".utf8))
    exit(2)
}

let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.usesLanguageCorrection = false
request.recognitionLanguages = ["en-US"]
try VNImageRequestHandler(cgImage: image).perform([request])

let width = Double(image.width)
let height = Double(image.height)
let results = (request.results ?? []).compactMap { observation -> ScreenText? in
    guard let candidate = observation.topCandidates(1).first else { return nil }
    let bounds = observation.boundingBox
    return ScreenText(text: candidate.string, confidence: candidate.confidence,
                      x: Int(bounds.minX * width), y: Int((1 - bounds.maxY) * height),
                      width: Int(bounds.width * width), height: Int(bounds.height * height))
}

let encoded = try JSONEncoder().encode(results)
FileHandle.standardOutput.write(encoded)
