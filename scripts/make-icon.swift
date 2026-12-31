// Draws AppIcon.icns: swift scripts/make-icon.swift
import AppKit
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let shape = NSBezierPath(roundedRect: CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s), xRadius: 186 * s, yRadius: 186 * s)
    NSGradient(starting: NSColor(srgbRed: 0.16, green: 0.62, blue: 0.95, alpha: 1),
               ending: NSColor(srgbRed: 0.36, green: 0.36, blue: 0.93, alpha: 1))!.draw(in: shape, angle: -45)
    NSColor.white.setFill()
    for (i, h) in [120, 260, 420, 200, 340, 160].enumerated() {
        let height = CGFloat(h) * s
        NSBezierPath(roundedRect: CGRect(x: CGFloat(272 + i * 86) * s, y: 512 * s - height / 2, width: 50 * s, height: height),
                     xRadius: 25 * s, yRadius: 25 * s).fill()
    }
    NSGraphicsContext.current!.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}
for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", "AppIcon.icns"]
try! tool.run()
tool.waitUntilExit()
exit(tool.terminationStatus)
