import AVKit
import AVFoundation
import SwiftUI

final class SampleBufferView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

@MainActor
final class PiPController: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    let sourceView = SampleBufferView()
    private let renderer = SubtitleRenderer()
    private var controller: AVPictureInPictureController?
    private var state = DisplayState.idle
    private var timer: Timer?
    private var paused = false
    private var wantsPiP = false
    private var possibleObservation: NSKeyValueObservation?

    var onError: ((String) -> Void)?
    var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    override init() {
        super.init()
        sourceView.backgroundColor = .black
        sourceView.displayLayer.videoGravity = .resizeAspect
    }

    func start() {
        prepare()
        guard let controller else { onError?("无法创建系统画中画"); return }
        wantsPiP = true
        paused = false
        setTimebaseRate(1)
        render()
        if timer == nil {
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.render() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        startWhenPossible(controller)
    }

    func stop() {
        wantsPiP = false
        possibleObservation = nil
        timer?.invalidate()
        timer = nil
        controller?.stopPictureInPicture()
        sourceView.displayLayer.flush()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    func update(_ state: DisplayState) {
        self.state = state
        render()
    }

    private func prepare() {
        guard controller == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            onError?("画中画音频会话配置失败：\(error.localizedDescription)")
            return
        }
        var timebase: CMTimebase?
        CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase
        )
        sourceView.displayLayer.controlTimebase = timebase
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: sourceView.displayLayer,
            playbackDelegate: self
        )
        controller = AVPictureInPictureController(contentSource: source)
        controller?.delegate = self
        controller?.requiresLinearPlayback = true
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
    }

    private func startWhenPossible(_ controller: AVPictureInPictureController) {
        possibleObservation = nil
        guard wantsPiP, !controller.isPictureInPictureActive else { return }
        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
            return
        }
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self, self.wantsPiP, observed.isPictureInPicturePossible else { return }
                self.possibleObservation = nil
                observed.startPictureInPicture()
            }
        }
    }

    private func render() {
        guard controller != nil, !paused else { return }
        let layer = sourceView.displayLayer
        if !layer.isReadyForMoreMediaData { layer.flush() }
        let now = layer.controlTimebase.map { CMTimebaseGetTime($0) } ?? CMClockGetTime(CMClockGetHostTimeClock())
        if let sample = renderer.render(state, at: now) {
            layer.enqueue(sample)
            if layer.status == .failed {
                onError?("字幕渲染失败：\(layer.error?.localizedDescription ?? "未知错误")")
            }
        }
    }

    private func setTimebaseRate(_ rate: Double) {
        if let timebase = sourceView.displayLayer.controlTimebase {
            CMTimebaseSetRate(timebase, rate: rate)
        }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        paused = !playing
        setTimebaseRate(playing ? 1 : 0)
        if playing { render() }
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { paused }

    func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize renderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion: @escaping () -> Void) {
        completion()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        wantsPiP = false
        onError?("画中画启动失败：\(error.localizedDescription)")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        wantsPiP = false
        possibleObservation = nil
    }

    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ controller: AVPictureInPictureController) -> Bool { true }
}

struct PiPPreview: UIViewRepresentable {
    let controller: PiPController

    func makeUIView(context: Context) -> SampleBufferView { controller.sourceView }
    func updateUIView(_ uiView: SampleBufferView, context: Context) {}
}

