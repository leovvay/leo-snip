import Foundation

/// Line reconstruction of the benchmark's ocrbench.swift, unchanged.
struct TextBox {
    var minX: Double
    var cy: Double  // vertical centre, Vision convention (0 = bottom, 1 = top)
    var h: Double
    var text: String
}

/// Sort top-to-bottom, group boxes whose vertical centres are within half a line height, then left-to-right.
func reconstructLines(_ boxes: [TextBox]) -> String {
    let sorted = boxes.sorted { $0.cy > $1.cy }
    var lines: [[TextBox]] = []
    for b in sorted {
        if let last = lines.last {
            let meanCy = last.reduce(0) { $0 + $1.cy } / Double(last.count)
            let meanH = last.reduce(0) { $0 + $1.h } / Double(last.count)
            if abs(b.cy - meanCy) <= 0.5 * meanH {
                lines[lines.count - 1].append(b)
                continue
            }
        }
        lines.append([b])
    }
    return lines
        .map { $0.sorted { $0.minX < $1.minX }.map(\.text).joined(separator: " ") }
        .joined(separator: "\n")
}
