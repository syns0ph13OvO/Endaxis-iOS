import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

final class CaptureEngine: NSObject, SCContentSharingPickerObserver, SCStreamOutput, SCStreamDelegate {
    var onState: ((DisplayState) -> Void)?
    var onStatus: ((String) -> Void)?

    private let picker = SCContentSharingPicker.shared
    private let captureQueue = DispatchQueue(label: "endaxis.capture", qos: .userInitiated)
    private var stream: SCStream?
    private var axis: AxisEngine?
    private var detector = FrameDetector()
    private var lastState: DisplayState?
    private var lastFrameTime: CMTime = .invalid
    private var diagnosticFrames = 15
    private var lastDiagnostic = ""

    func startAxis(names: [String], steps: [AxisStep]) {
        captureQueue.sync {
            axis = AxisEngine(names: names, steps: steps)
            detector.reset()
            lastState = nil
            lastFrameTime = .invalid
            diagnosticFrames = 15
            lastDiagnostic = ""
            publish(axis?.update(power: nil))
        }
        onStatus?(stream == nil ? "等待系统录屏" : "实时识别中")
    }

    @MainActor
    func presentFullDisplayPicker() {
        guard picker.isAvailable else { onStatus?("此设备不支持全屏录屏"); return }
        var configuration = SCContentSharingPickerConfiguration()
        configuration.showsMicrophoneControl = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    @MainActor
    func stop() async {
        captureQueue.sync { axis = nil }
        if let stream {
            try? await stream.stopCapture()
            self.stream = nil
        }
        picker.isActive = false
        picker.remove(self)
        onStatus?("未录屏")
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for oldStream: SCStream?) {
        Task { @MainActor in await startStream(filter: filter) }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            picker.isActive = false
            self.onStatus?("已取消录屏")
        }
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in self.onStatus?("录屏选择器打开失败") }
    }

    @MainActor
    private func startStream(filter: SCContentFilter) async {
        if let stream {
            try? await stream.stopCapture()
            self.stream = nil
        }
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = false

        do {
            let newStream = SCStream(filter: filter, configuration: configuration, delegate: self)
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
            try await newStream.startCapture()
            stream = newStream
            onStatus?("实时识别中")
        } catch {
            onStatus?("录屏启动失败：\(error.localizedDescription)")
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, axis != nil,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let frameTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if lastFrameTime.isValid, frameTime.isValid,
           CMTimeCompare(CMTimeSubtract(frameTime, lastFrameTime), CMTime(value: 1, timescale: 15)) < 0 {
            return
        }
        lastFrameTime = frameTime
        let result = detector.update(pixelBuffer: pixelBuffer)
        publish(axis?.update(events: result.events, power: result.power))
        diagnosticFrames += 1
        if (result.fault && result.diagnostic != lastDiagnostic) || diagnosticFrames >= 15 {
            onStatus?(result.diagnostic)
            lastDiagnostic = result.diagnostic
            diagnosticFrames = 0
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.stream = nil
            self.onStatus?("录屏已停止：\(error.localizedDescription)")
        }
    }

    private func publish(_ state: DisplayState?) {
        guard let state, state != lastState else { return }
        lastState = state
        onState?(state)
    }
}

