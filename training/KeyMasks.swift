// Training data only. Render keyboard legends with the same fonts used by Mac apps.
// stdin is a JSON array, stdout contains a sequence of length-prefixed PNGs.
import AppKit

struct Sample: Decodable {
    let text: String
    let size: Int
    let scale: Int
    let mono: Bool
    let bold: Bool
}

func render(_ sample: Sample) -> Data {
    let weight: NSFont.Weight = sample.bold ? .medium : .regular
    let size = CGFloat(sample.size)
    let font = sample.mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
                           : NSFont.systemFont(ofSize: size, weight: weight)
    let run = NSAttributedString(string: sample.text, attributes: [.font: font, .foregroundColor: NSColor.white])
    let width = Int(ceil(run.size().width)) + 8
    let height = Int(ceil(run.size().height)) + 8
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * sample.scale,
                               pixelsHigh: height * sample.scale, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    ctx.cgContext.scaleBy(x: CGFloat(sample.scale), y: CGFloat(sample.scale))
    NSColor.black.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    run.draw(at: NSPoint(x: 4, y: 4))
    ctx.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let input = FileHandle.standardInput.readDataToEndOfFile()
let rows = try JSONDecoder().decode([Sample].self, from: input)
for row in rows {
    autoreleasepool {
        let image = render(row)
        var length = UInt32(image.count).littleEndian
        withUnsafeBytes(of: &length) { FileHandle.standardOutput.write(Data($0)) }
        FileHandle.standardOutput.write(image)
    }
}
