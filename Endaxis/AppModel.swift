import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var names: [String]
    @Published var steps: [AxisStep]
    @Published private(set) var display = DisplayState.idle {
        didSet { pip.update(display) }
    }
    @Published private(set) var captureStatus = "未录屏"
    @Published private(set) var isRunning = false
    @Published var errorMessage: String?

    let pip = PiPController()
    private let defaultsKey = "endaxis.native.v1"
    private lazy var capture: CaptureEngine = {
        let engine = CaptureEngine()
        engine.onState = { [weak self] state in
            Task { @MainActor in self?.display = state }
        }
        engine.onStatus = { [weak self] status in
            Task { @MainActor in self?.captureStatus = status }
        }
        return engine
    }()

    init() {
        var savedNames = ["甲", "乙", "丙", "丁"]
        var savedSteps = [AxisStep.power(1), .action(.skill, slot: 0)]
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode(SavedAxis.self, from: data),
           saved.names.count == 4, saved.steps.count <= 100, saved.steps.allSatisfy(\.isValid) {
            savedNames = saved.names
            savedSteps = saved.steps
        }
        names = savedNames
        steps = savedSteps
        pip.onError = { [weak self] message in self?.errorMessage = message }
    }

    var displayNames: [String] {
        names.enumerated().map { index, name in
            let value = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2))
            return value.isEmpty ? ["甲", "乙", "丙", "丁"][index] : value
        }
    }

    func updateName(_ value: String, at index: Int) {
        names[index] = String(value.prefix(2))
        save()
    }

    func addAction(_ kind: ActionKind, slot: Int) {
        guard steps.count < 100, kind != .power else { return }
        steps.append(.action(kind, slot: slot)); save()
    }

    func addPower(_ amount: Int) {
        guard steps.count < 100 else { return }
        steps.append(.power(amount)); save()
    }

    func delete(at offsets: IndexSet) {
        steps.remove(atOffsets: offsets); save()
    }

    func move(from offsets: IndexSet, to destination: Int) {
        steps.move(fromOffsets: offsets, toOffset: destination); save()
    }

    func startAxis() {
        guard !steps.isEmpty, steps.allSatisfy(\.isValid) else {
            errorMessage = "请先添加有效轴步骤"
            return
        }
        guard pip.isSupported else {
            errorMessage = "此设备不支持系统画中画"
            return
        }
        isRunning = true
        capture.startAxis(names: displayNames, steps: steps)
        pip.start()
    }

    func presentCapture() {
        guard isRunning else { errorMessage = "请先开始轴"; return }
        capture.presentFullDisplayPicker()
    }

    func stop() async {
        await capture.stop()
        pip.stop()
        isRunning = false
        display = .idle
        captureStatus = "未录屏"
    }

    func exportCode() -> String {
        do { return try ShareCodec.encode(names: displayNames, steps: steps) }
        catch { errorMessage = error.localizedDescription; return "" }
    }

    func importCode(_ code: String) {
        do {
            let payload = try ShareCodec.decode(code)
            names = payload.names
            steps = payload.steps
            save()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() {
        let saved = SavedAxis(names: names, steps: steps)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}

private struct SavedAxis: Codable {
    let names: [String]
    let steps: [AxisStep]
}

