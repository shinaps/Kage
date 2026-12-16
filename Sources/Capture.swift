import AppKit
import ScreenCaptureKit

enum KageError: Error {
    case missingDisplay
}

enum Signal: Sendable {
    case frame(Coverage)
    case blank
}

// SCStream invokes sample processing on the dedicated serial queue. Its
// delegate may finish the continuation from another queue but never touches
// the detector. Retain at most the latest analysis, never a frame backlog.
final class Capture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var detector = Detector()
    private var last: Coverage?
    private let queue = DispatchQueue(label: "jp.shinaps.Kage.analysis", qos: .userInitiated)
    private let output: AsyncStream<Signal>.Continuation
    let events: AsyncStream<Signal>
    private var stream: SCStream?

    override init() {
        (events, output) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        super.init()
    }

    @MainActor
    func start(display: SCDisplay, excluding app: SCRunningApplication, width: Int, height: Int,
               timeout: Duration) async throws {
        let filter = SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.captureDynamicRange = .SDR
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = false
        config.capturesAudio = false
        config.queueDepth = 3
        config.minimumFrameInterval = CMTime(value: 1, timescale: 20)
        let source = SCStream(filter: filter, configuration: config, delegate: self)
        try source.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        stream = source
        try await StreamStart.wait(timeout: timeout) { finish in
            // A stop issued during startup can be too early. A late
            // success must stop its own stream, never the replacement.
            let completed: @MainActor @Sendable (Error?) -> Void = { [weak self, weak source] error in
                if error == nil, let source, self?.stream !== source {
                    source.stopCapture(completionHandler: nil)
                }
                finish(error)
            }
            source.startCapture { error in Task { @MainActor in completed(error) } }
        }
    }

    @MainActor
    func stop() {
        output.finish()
        let source = stream
        stream = nil
        source?.stopCapture(completionHandler: nil)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        output.finish()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let items = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [NSDictionary],
              let raw = items.first?[SCStreamFrameInfo.status] as? Int, let status = SCFrameStatus(rawValue: raw)
        else { return }
        switch status {
        case .idle, .started: return
        case .complete: break
        case .stopped:
            output.finish()
            return
        default:
            last = nil
            output.yield(.blank)
            return
        }
        if let image = sampleBuffer.imageBuffer { process(image) }
    }

    private func process(_ image: CVPixelBuffer) {
        guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return }
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(image)
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        let coverage = detector.analyze(bgra: pixels, stride: stride, width: width, height: height)
        if coverage != last {
            last = coverage
            output.yield(.frame(coverage))
        }
    }
}
