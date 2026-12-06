import CoreGraphics
import Foundation
import ImageIO
import Vision

/// The benchmark configuration (`ocrbench --api new --level accurate --langs ru-RU,en-US --correction on --boxes`):
/// RecognizeTextRequest, .accurate, ru-RU + en-US, no language detection, language correction on, topCandidates(1).
/// There is no `.fast` path: it cannot read Cyrillic.
struct VisionRecognizer: VisionTextRecognizing {
    static let languages = ["ru-RU", "en-US"]

    func recognize(imageAt url: URL) async throws -> VisionRecord {
        let clock = ContinuousClock()
        let l0 = clock.now
        let cg = try Self.loadImage(url)
        let l1 = clock.now

        var req = RecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = Self.localeLanguages(Self.languages, supported: req.supportedRecognitionLanguages)
        req.automaticallyDetectsLanguage = false
        req.usesLanguageCorrection = true

        let t0 = clock.now
        let observations = try await req.perform(on: cg)
        let t1 = clock.now

        var boxes: [TextBox] = []
        var obs: [VisionObservation] = []
        for ob in observations {
            guard let cand = ob.topCandidates(1).first else { continue }
            let xs = [ob.topLeft.x, ob.topRight.x, ob.bottomLeft.x, ob.bottomRight.x]
            let ys = [ob.topLeft.y, ob.topRight.y, ob.bottomLeft.y, ob.bottomRight.y]
            let minX = Double(xs.min()!), maxX = Double(xs.max()!)
            let minY = Double(ys.min()!), maxY = Double(ys.max()!)
            boxes.append(TextBox(minX: minX, cy: (minY + maxY) / 2, h: maxY - minY, text: cand.string))
            // Vision gives lower-left-origin normalized coords; the record uses a top-left-origin box.
            obs.append(VisionObservation(text: cand.string, conf: Double(cand.confidence),
                                         x: minX, y: 1.0 - maxY, w: maxX - minX, h: maxY - minY))
        }
        return VisionRecord(text: reconstructLines(boxes), imageWidth: cg.width, imageHeight: cg.height,
                            observations: obs, loadMs: milliseconds(l1 - l0), ocrMs: milliseconds(t1 - t0))
    }

    private static func loadImage(_ url: URL) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw VisionRecognitionError.cannotOpenImage
        }
        let opts: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        guard let img = CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary) else {
            throw VisionRecognitionError.cannotDecodeImage
        }
        return img
    }

    private static func localeLanguages(_ requested: [String], supported: [Locale.Language]) -> [Locale.Language] {
        requested.map { r in
            let want = Locale.Language(identifier: r)
            // Prefer the exact supported entry (so "ru-RU" matches "ru-Cyrl-RU"); otherwise pass through.
            return supported.first { $0.maximalIdentifier == want.maximalIdentifier } ?? want
        }
    }
}
