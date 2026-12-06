import Foundation

/// One Vision observation, normalized image coords, TOP-LEFT origin (y grows downward).
struct VisionObservation {
    var text: String
    var conf: Double
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    /// Same rendering as ocrbench.swift: the merge rules were frozen on these rounded values.
    func render() -> String {
        func f(_ v: Double) -> String { String(format: "%.6f", v) }
        return "{\"text\":" + jsonEscape(text) + ",\"conf\":" + String(format: "%.4f", conf)
            + ",\"x\":" + f(x) + ",\"y\":" + f(y) + ",\"w\":" + f(w) + ",\"h\":" + f(h) + "}"
    }
}

/// What `ocrbench --api new --boxes` writes for one image: the Vision input of hybrid_B.merge.
struct VisionRecord {
    var text: String
    var imageWidth: Int
    var imageHeight: Int
    var observations: [VisionObservation]
    /// Image decode, milliseconds.
    var loadMs: Double
    /// RecognizeTextRequest.perform only, milliseconds (the benchmark's `ms`).
    var ocrMs: Double

    /// The record as JSON, with the keys hybrid_B.merge reads.
    func json() -> String {
        "{\"ok\":true,\"error\":null,\"text\":" + jsonEscape(text)
            + ",\"img_w\":\(imageWidth),\"img_h\":\(imageHeight)"
            + ",\"obs\":[" + observations.map { $0.render() }.joined(separator: ",") + "]}"
    }
}
