import AppKit
import SwiftUI

final class BubbleModel: ObservableObject {
    @Published var guess = ""
    @Published var finishing = false
    @Published var levels = [CGFloat](repeating: 0, count: 5)
}

struct BubbleView: View {
    @ObservedObject var model: BubbleModel
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(model.finishing ? Color.gray : Color.red).frame(width: 9, height: 9)
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { i in
                    Capsule().fill(Color.primary.opacity(0.7)).frame(width: 3, height: 4 + 14 * model.levels[i])
                }
            }.frame(height: 18)
            Text(model.guess.isEmpty ? (model.finishing ? "Finishing…" : "Listening…") : model.guess)
                .font(.system(size: 13)).lineLimit(1).truncationMode(.head)
                .foregroundStyle(model.guess.isEmpty ? .secondary : .primary)
        }
        .padding(.horizontal, 12).frame(height: 32)
        .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(Capsule().stroke(Color.primary.opacity(0.15)))
        .frame(width: Bubble.size.width, height: Bubble.size.height, alignment: .leading)
    }
}

/// Floats above other apps and never takes focus or clicks.
final class Bubble {
    static let size = CGSize(width: 380, height: 36)
    let model = BubbleModel()
    private let panel: NSPanel

    init() {
        panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: BubbleView(model: model))
    }

    func reset() {
        model.guess = ""; model.finishing = false
        model.levels = [CGFloat](repeating: 0, count: 5)
    }

    func addLevel(_ v: CGFloat) { model.levels = Array(model.levels.dropFirst()) + [min(1, v)] }
    func hide() { panel.orderOut(nil) }

    func show(at target: CGRect, source: Caret.Source) {
        guard let primary = NSScreen.screens.first else { return }
        let r = CGRect(x: target.minX, y: primary.frame.maxY - target.maxY, width: target.width, height: target.height)
        let middle = CGPoint(x: r.midX, y: r.midY)
        let screen = (source == .none ? NSScreen.main : NSScreen.screens.first { $0.frame.contains(middle) }) ?? primary
        let area = screen.visibleFrame
        var p: CGPoint
        switch source {
        case .cursor:
            p = CGPoint(x: r.minX + 6, y: r.minY - Self.size.height - 4)
            if p.y < area.minY { p.y = r.maxY + 4 }
        case .field:
            p = CGPoint(x: r.minX, y: r.maxY + 6)
        case .window:
            p = CGPoint(x: r.midX - Self.size.width / 2, y: r.minY + 90)
        case .none:
            p = CGPoint(x: area.midX - Self.size.width / 2, y: area.minY + 60)
        }
        p.x = max(area.minX + 4, min(p.x, area.maxX - Self.size.width - 4))
        p.y = max(area.minY + 4, min(p.y, area.maxY - Self.size.height - 4))
        panel.setFrameOrigin(p)
        panel.orderFrontRegardless()
    }
}
