import Foundation

enum ActionKind: String, Codable, CaseIterable, Identifiable {
    case skill, link, ultimate, power
    var id: String { rawValue }
    var label: String {
        switch self {
        case .skill: "技能"
        case .link: "连携"
        case .ultimate: "终结"
        case .power: "技力"
        }
    }
}

struct AxisStep: Identifiable, Codable, Hashable {
    var id = UUID()
    var kind: ActionKind
    var slot: Int?
    var amount: Int?

    private enum CodingKeys: String, CodingKey { case kind = "type", slot, amount }

    static func action(_ kind: ActionKind, slot: Int) -> AxisStep {
        AxisStep(kind: kind, slot: slot)
    }

    static func power(_ amount: Int) -> AxisStep {
        AxisStep(kind: .power, amount: amount)
    }

    var isValid: Bool {
        switch kind {
        case .power: (1...3).contains(amount ?? 0)
        case .skill, .link, .ultimate: (0...3).contains(slot ?? -1) && amount == nil
        }
    }

    func label(names: [String]) -> String {
        if kind == .power { return "需 \(amount ?? 0) 格技力" }
        let slot = slot ?? 0
        let name = names.indices.contains(slot) ? names[slot] : "槽位 \(slot + 1)"
        return "\(name)·\(kind.label)"
    }
}

struct DetectionEvent: Equatable {
    let kind: ActionKind
    let slot: Int
}

struct DisplayState: Equatable {
    var current = "未开启"
    var next = "—"
    var status = "编辑轴后开始"
    var progress = "—"
    var power = "技力 —"

    static let idle = DisplayState()
}

struct AxisEngine {
    private let names: [String]
    private let steps: [AxisStep]
    private var index = 0
    private var done = false
    private var status = "等待画面"
    private var power: Int?

    init(names: [String], steps: [AxisStep]) {
        self.names = names
        self.steps = steps
    }

    var isComplete: Bool { done }

    mutating func update(events: [DetectionEvent] = [], power: Int?) -> DisplayState {
        self.power = power
        guard !steps.isEmpty else {
            status = "空轴"
            return display
        }
        guard !done else { return display }

        if case .power? = steps[safe: index]?.kind,
           let required = steps[index].amount,
           let power, power >= required {
            advance(message: "技力满足")
        }

        for event in events {
            guard !done else { break }
            let expected = steps[safe: index]
            if expected?.kind == event.kind, expected?.slot == event.slot {
                advance(message: "操作已确认")
            } else {
                status = "非当前操作，未推进"
            }
        }
        return display
    }

    private mutating func advance(message: String) {
        index += 1
        status = message
        if index >= steps.count {
            done = true
            status = "本轮完成"
        }
    }

    private var display: DisplayState {
        guard !steps.isEmpty else { return DisplayState(status: "空轴") }
        if done {
            return DisplayState(current: "本轮完成", next: "—", status: "可停止录屏", progress: "完成", power: powerText)
        }
        return DisplayState(
            current: steps[index].label(names: names),
            next: steps[safe: index + 1]?.label(names: names) ?? "—",
            status: status,
            progress: "\(index + 1) / \(steps.count)",
            power: powerText
        )
    }

    private var powerText: String {
        power.map { "技力 \($0) / 3" } ?? "技力 —"
    }
}

private extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
