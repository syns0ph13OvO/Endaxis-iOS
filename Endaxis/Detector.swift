import CoreGraphics
import CoreVideo

private enum Region {
    case rect(Double, Double, Double, Double)
    case circle(Double, Double, Double, Double)
}

private enum ScoreMode { case white, bright, luma }

private enum Calibration {
    static let skillIcon = Region.circle(858 / 1448, 961 / 1116, 48 / 1448, 48 / 1116)
    static let linkPopup = Region.circle(796 / 1436, 683 / 1332, 75 / 1436, 75 / 1332)
    static let linkBar = Region.rect(1060 / 1436, 325 / 1332, 1220 / 1436, 350 / 1332)
    static let ultimateGlow = Region.rect(860 / 1654, 660 / 1096, 1015 / 1654, 875 / 1096)
    static let ultimateHUD = Region.circle(1265 / 1654, 819 / 1096, 70 / 1654, 70 / 1096)
    static let power = [
        CGPoint(x: 115 / 1448, y: 977 / 1116),
        CGPoint(x: 285 / 1448, y: 977 / 1116),
        CGPoint(x: 460 / 1448, y: 977 / 1116)
    ]
}

private struct Features {
    let primary: Double
    let secondary: Double
}

private struct DetectorMachine {
    let kind: ActionKind
    let slot: Int
    private var state = 0
    private var count = 0
    private var quiet = 0
    private var armed = false

    init(kind: ActionKind, slot: Int = 0) {
        self.kind = kind
        self.slot = slot
    }

    mutating func update(_ f: Features) -> DetectionEvent? {
        switch kind {
        case .skill:
            if state == 0 {
                count = f.primary > 0.22 ? count + 1 : 0
                if count >= 2 { state = 1; count = 0 }
            } else if state == 1 {
                count = f.primary < 0.06 ? count + 1 : 0
                if count >= 2 { state = 2; count = 0; return event }
            } else {
                count = f.primary > 0.22 ? count + 1 : 0
                if count >= 6 { state = 0; count = 0 }
            }
        case .link:
            if state == 0 {
                quiet = f.primary < 45 ? quiet + 1 : 0
                if quiet >= 8 { armed = true }
                count = armed && f.primary > 47 && f.secondary > 0.20 ? count + 1 : 0
                if count >= 2 { state = 1; count = 0 }
            } else if state == 1 {
                count = f.secondary < 0.13 ? count + 1 : 0
                if count >= 2 { state = 2; count = 0; return event }
            }
        case .ultimate:
            if state == 0 {
                count = f.primary > 0.16 ? count + 1 : 0
                if count >= 2 { state = 1; count = 0 }
            } else if state == 1 {
                count = f.secondary < 0.04 ? count + 1 : 0
                if count >= 3 { state = 2; count = 0 }
            } else if state == 2 {
                count = f.secondary > 0.10 ? count + 1 : 0
                if count >= 3 { state = 3; count = 0; return event }
            }
        case .power:
            break
        }
        return nil
    }

    private var event: DetectionEvent { DetectionEvent(kind: kind, slot: slot) }
}

struct FrameResult {
    let events: [DetectionEvent]
    let power: Int?
}

struct FrameDetector {
    private var machines = [
        DetectorMachine(kind: .skill),
        DetectorMachine(kind: .link),
        DetectorMachine(kind: .ultimate)
    ]

    mutating func reset() {
        machines = [DetectorMachine(kind: .skill), DetectorMachine(kind: .link), DetectorMachine(kind: .ultimate)]
    }

    mutating func update(pixelBuffer: CVPixelBuffer) -> FrameResult {
        guard let pixels = PixelReader(pixelBuffer) else { return FrameResult(events: [], power: nil) }
        let features = [
            Features(primary: pixels.score(Calibration.skillIcon, mode: .white), secondary: 0),
            Features(primary: pixels.score(Calibration.linkPopup, mode: .luma), secondary: pixels.score(Calibration.linkBar, mode: .white)),
            Features(primary: pixels.score(Calibration.ultimateGlow, mode: .bright), secondary: pixels.score(Calibration.ultimateHUD, mode: .white))
        ]
        var events: [DetectionEvent] = []
        for index in machines.indices {
            if let event = machines[index].update(features[index]) { events.append(event) }
        }
        return FrameResult(events: events, power: pixels.power())
    }
}

private final class PixelReader {
    private let buffer: CVPixelBuffer
    private let base: UnsafeMutableRawPointer
    private let width: Int
    private let height: Int
    private let stride: Int

    init?(_ buffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            return nil
        }
        self.buffer = buffer
        self.base = base
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
        stride = CVPixelBufferGetBytesPerRow(buffer)
    }

    deinit { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

    func score(_ region: Region, mode: ScoreMode) -> Double {
        let values: (Double, Double, Double, Double)
        switch region {
        case let .rect(x1, y1, x2, y2): values = (x1, y1, x2, y2)
        case let .circle(cx, cy, rx, ry): values = (cx - rx, cy - ry, cx + rx, cy + ry)
        }
        let x0 = max(0, Int(values.0 * Double(width)))
        let y0 = max(0, Int(values.1 * Double(height)))
        let x1 = min(width - 1, Int(values.2 * Double(width)))
        let y1 = min(height - 1, Int(values.3 * Double(height)))
        let step = max(2, min(width, height) / 180)
        var hits = 0, total = 0
        var lumaSum = 0.0

        for y in Swift.stride(from: y0, through: y1, by: step) {
            for x in Swift.stride(from: x0, through: x1, by: step) {
                if case let .circle(cx, cy, rx, ry) = region {
                    let dx = Double(x) / Double(width) - cx
                    let dy = Double(y) / Double(height) - cy
                    if dx * dx / (rx * rx) + dy * dy / (ry * ry) > 1 { continue }
                }
                let (r, g, b) = color(x: x, y: y)
                let low = min(r, min(g, b)), high = max(r, max(g, b))
                let luma = Double(r + g + b) / 3
                lumaSum += luma
                total += 1
                if mode == .white && low > 170 && high - low < 85 { hits += 1 }
                if mode == .bright && luma > 145 { hits += 1 }
            }
        }
        guard total > 0 else { return 0 }
        return mode == .luma ? lumaSum / Double(total) : Double(hits) / Double(total)
    }

    func power() -> Int {
        Calibration.power.reduce(into: 0) { count, point in
            let x = min(width - 2, max(1, Int(point.x * CGFloat(width))))
            let y = min(height - 2, max(1, Int(point.y * CGFloat(height))))
            var r = 0, g = 0, b = 0
            for dy in -1...1 {
                for dx in -1...1 {
                    let rgb = color(x: x + dx, y: y + dy)
                    r += rgb.0; g += rgb.1; b += rgb.2
                }
            }
            r /= 9; g /= 9; b /= 9
            if g > 160 && r > 140 && b < g * 3 / 4 && g - b > 50 { count += 1 }
        }
    }

    private func color(x: Int, y: Int) -> (Int, Int, Int) {
        let pointer = base.advanced(by: y * stride + x * 4).assumingMemoryBound(to: UInt8.self)
        return (Int(pointer[2]), Int(pointer[1]), Int(pointer[0]))
    }
}
