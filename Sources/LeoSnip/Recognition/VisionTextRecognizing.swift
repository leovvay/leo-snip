import Foundation

/// Apple Vision side of the hybrid: one image file in, one Vision record out.
protocol VisionTextRecognizing {
    func recognize(imageAt url: URL) async throws -> VisionRecord
}

enum VisionRecognitionError: Error, CustomStringConvertible {
    case cannotOpenImage
    case cannotDecodeImage

    var description: String {
        switch self {
        case .cannotOpenImage: return "cannot open image"
        case .cannotDecodeImage: return "cannot decode image"
        }
    }
}
