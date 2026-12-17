import Metal
import QuartzCore

// A stream can miss a presentation even when the display is smooth. Measure
// the presentation of a separate animated patch without recording the screen.
// Only the drawing queue submits work. Metal's callbacks and the main actor
// share the sample list and the stop flag under the same lock.
final class PresentationClock: @unchecked Sendable {
    private let layer = CAMetalLayer()
    private let queue = DispatchQueue(label: "Kage.QA.Clock", qos: .userInteractive)
    private let lock = NSLock()
    private var running = true
    private var times = [Int]()

    @MainActor
    init?(parent: CALayer) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commands = device.makeCommandQueue() else { return nil }
        layer.frame = CGRect(x: 42, y: 40, width: 48, height: 48)
        layer.device = device
        layer.drawableSize = layer.frame.size
        layer.displaySyncEnabled = true
        parent.addSublayer(layer)
        queue.async { self.draw(commands) }
    }

    private func draw(_ commands: MTLCommandQueue) {
        var alternate = false
        while lock.withLock({ running }) {
            let submitted = autoreleasepool {
                guard let drawable = layer.nextDrawable(),
                      let command = commands.makeCommandBuffer() else { return false }
                let pass = MTLRenderPassDescriptor()
                let color = pass.colorAttachments[0]!
                color.texture = drawable.texture
                color.loadAction = .clear
                color.storeAction = .store
                color.clearColor = MTLClearColorMake(alternate ? 0.2 : 0.3, 0, 0, 1)
                alternate.toggle()
                guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
                encoder.endEncoding()
                drawable.addPresentedHandler { [self] presented in
                    // Never use callback arrival or command submission as
                    // display time. A discarded drawable has no visible frame.
                    let time = presented.presentedTime
                    if time > 0 { lock.withLock { times.append(Int(time * 1000)) } }
                }
                command.present(drawable)
                command.commit()
                return true
            }
            if !submitted { break }
        }
    }

    // A hint for the single-case runner only. The final timeline after
    // draining callbacks decides whether the suspected gap was real.
    func hasGap(since start: CFTimeInterval) -> Bool {
        let snapshot = lock.withLock { times }.sorted()
        let base = Int(start * 1000)
        return zip(snapshot, snapshot.dropFirst()).contains { a, b in
            b > base + 600 && a < base + 1600 && b - a > 17
        }
    }

    func finish() async throws -> [Int] {
        lock.withLock { running = false }
        try await Task.sleep(for: .milliseconds(120))
        return lock.withLock { times.sorted() }
    }
}
