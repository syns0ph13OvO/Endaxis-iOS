import CoreGraphics
import CoreVideo
import Foundation

private let referenceWidth = 2360.0
private let referenceHeight = 1640.0
private let skillCenters = [
    (x: 1770.0, y: 1483.0), (x: 1744.0, y: 1312.0),
    (x: 1851.0, y: 1169.0), (x: 2013.0, y: 1132.0)
]
private let linkColumns = [(1685.0, 1812.0), (1852.0, 1975.0), (2015.0, 2138.0), (2178.0, 2305.0)]

private struct IconFeatures {
    let mean: Double
    let q90: Double
    let ring: Double
}

private struct ArcFeatures {
    let edge: Double
    let power: Double
    let white: Double
}

/// Shared by ultimate and link gauges. Initial empty gauges never emit an event.
struct DischargeMachine {
    let kind: ActionKind
    let slot: Int
    let readyThreshold: Double
    let emptyThreshold: Double
    let rearmThreshold: Double

    private enum Phase { case unknown, ready, spent }
    private enum Target { case present, empty }
    private var phase = Phase.unknown
    private var target: Target?
    private var count = 0

    init(kind: ActionKind, slot: Int, ready: Double, empty: Double, rearm: Double) {
        self.kind = kind
        self.slot = slot
        readyThreshold = ready
        emptyThreshold = empty
        rearmThreshold = rearm
    }

    mutating func reset() {
        phase = .unknown
        target = nil
        count = 0
    }

    mutating func update(value: Double?, hudValid: Bool) -> DetectionEvent? {
        guard hudValid, let value else {
            target = nil
            count = 0
            return nil
        }

        let nextTarget: Target?
        switch phase {
        case .unknown:
            if value <= emptyThreshold { nextTarget = .empty }
            else if value >= readyThreshold { nextTarget = .present }
            else { nextTarget = nil }
        case .ready:
            nextTarget = value <= emptyThreshold ? .empty : nil
        case .spent:
            nextTarget = value >= rearmThreshold ? .present : nil
        }

        guard let nextTarget else {
            target = nil
            count = 0
            return nil
        }
        if target == nextTarget { count += 1 }
        else { target = nextTarget; count = 1 }
        guard count >= 3 else { return nil }

        target = nil
        count = 0
        switch (phase, nextTarget) {
        case (.unknown, .present), (.spent, .present):
            phase = .ready
        case (.unknown, .empty):
            phase = .spent
        case (.ready, .empty):
            phase = .spent
            return DetectionEvent(kind: kind, slot: slot)
        default:
            break
        }
        return nil
    }
}

private struct SkillMachine {
    let slot: Int
    private var baselineFrames = 0
    private var meanSum = 0.0
    private var q90Sum = 0.0
    private var readyMean = 0.0
    private var readyQ90 = 0.0
    private var pressWindow = 0
    private var darkFrames = 0
    private var recoverFrames = 0
    private var cooling = false

    init(slot: Int) { self.slot = slot }

    mutating func reset() { self = SkillMachine(slot: slot) }

    mutating func update(_ features: IconFeatures?, powerChanged: Bool, hudValid: Bool) -> DetectionEvent? {
        guard hudValid, let features else {
            pressWindow = 0
            darkFrames = 0
            return nil
        }

        if baselineFrames < 3 {
            meanSum += features.mean
            q90Sum += features.q90
            baselineFrames += 1
            if baselineFrames == 3 {
                readyMean = meanSum / 3
                readyQ90 = q90Sum / 3
            }
            return nil
        }

        if cooling {
            recoverFrames = features.q90 >= readyQ90 * 0.86 ? recoverFrames + 1 : 0
            if recoverFrames >= 6 {
                cooling = false
                recoverFrames = 0
                pressWindow = 0
                darkFrames = 0
            }
            return nil
        }

        if pressWindow > 0 { pressWindow -= 1 }
        let pressed = features.mean > readyMean * 1.18 && features.q90 > readyQ90 * 0.80
        if pressed {
            pressWindow = 6
            darkFrames = 0
        }

        let dark = features.q90 < readyQ90 * 0.82 || features.mean < readyMean * 0.80
        if pressWindow > 0 && dark {
            darkFrames += 1
            if darkFrames >= 2 && powerChanged {
                cooling = true
                pressWindow = 0
                darkFrames = 0
                recoverFrames = 0
                return DetectionEvent(kind: .skill, slot: slot)
            }
        } else if !dark {
            darkFrames = 0
        }

        if pressWindow == 0 && !dark {
            readyMean = readyMean * 0.98 + features.mean * 0.02
            readyQ90 = readyQ90 * 0.98 + features.q90 * 0.02
        }
        return nil
    }
}

func ultimateReading(edge: Double, white: Double) -> Double? {
    edge <= 40 && white > 0.10 ? nil : edge
}

struct FrameResult {
    let events: [DetectionEvent]
    let power: Int?
    let diagnostic: String
    let fault: Bool
}

struct FrameDetector {
    private var skills = (0..<4).map { SkillMachine(slot: $0) }
    private var ultimates = (0..<4).map {
        DischargeMachine(kind: .ultimate, slot: $0, ready: 55, empty: 40, rearm: 55)
    }
    private var links = (0..<4).map {
        DischargeMachine(kind: .link, slot: $0, ready: 0.75, empty: 0.25, rearm: 0.85)
    }
    private var powerHistory: [Double] = []

    mutating func reset() {
        skills = (0..<4).map { SkillMachine(slot: $0) }
        ultimates = (0..<4).map {
            DischargeMachine(kind: .ultimate, slot: $0, ready: 55, empty: 40, rearm: 55)
        }
        links = (0..<4).map {
            DischargeMachine(kind: .link, slot: $0, ready: 0.75, empty: 0.25, rearm: 0.85)
        }
        powerHistory.removeAll()
    }

    mutating func update(pixelBuffer: CVPixelBuffer) -> FrameResult {
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard format == kCVPixelFormatType_32BGRA ||
              format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else {
            return FrameResult(
                events: [], power: nil,
                diagnostic: "像素格式不支持：\(fourCC(format))，需要 BGRA 或 420f", fault: true
            )
        }
        guard let pixels = PixelReader(pixelBuffer) else {
            return FrameResult(
                events: [], power: nil,
                diagnostic: "像素读取失败：\(fourCC(format))", fault: true
            )
        }
        guard pixels.layoutAccepted else {
            return FrameResult(
                events: [], power: nil,
                diagnostic: "布局未标定：\(pixels.width)×\(pixels.height)，请使用 2360×1640 同比例横屏",
                fault: true
            )
        }

        let icons = (0..<4).map { pixels.icon($0) }
        let arcs = (0..<4).map { pixels.arc($0) }
        let hudCount = icons.filter { $0.ring >= 0.35 }.count
        let hudValid = hudCount >= 3
        let partyValid = pixels.partyValid()
        let powerFill = arcs.map(\.power).max() ?? 0

        if hudValid {
            powerHistory.append(powerFill)
            if powerHistory.count > 12 { powerHistory.removeFirst() }
        } else {
            powerHistory.removeAll()
        }
        let powerChanged = powerHistory.count >= 4 &&
            (powerHistory.max() ?? 0) - (powerHistory.min() ?? 0) >= 0.14
        let power = hudValid ? max(0, min(3, Int((powerFill / 0.53 * 3).rounded()))) : nil

        let linkFills = (0..<4).map { pixels.linkFill($0) }
        var events: [DetectionEvent] = []
        for slot in 0..<4 {
            if let event = skills[slot].update(hudValid ? icons[slot] : nil, powerChanged: powerChanged, hudValid: hudValid) {
                events.append(event)
            }
            let arc = arcs[slot]
            let ultimateValue = ultimateReading(edge: arc.edge, white: arc.white)
            if let event = ultimates[slot].update(value: hudValid ? ultimateValue : nil, hudValid: hudValid) {
                events.append(event)
            }
            if let event = links[slot].update(value: partyValid ? linkFills[slot] : nil, hudValid: partyValid) {
                events.append(event)
            }
        }

        let iconValues = icons.map { String(Int($0.q90.rounded())) }.joined(separator: "/")
        let ultimateValues = arcs.map { String(Int($0.edge.rounded())) }.joined(separator: "/")
        let linkValues = linkFills.map { String(Int(($0 * 100).rounded())) }.joined(separator: "/")
        let powerText = power.map { String($0) } ?? "—"
        let diagnostic = "HUD \(hudCount)/4｜技力 \(powerText)\n战 \(iconValues)｜终 \(ultimateValues)｜连 \(linkValues)"
        return FrameResult(events: events, power: power, diagnostic: diagnostic, fault: false)
    }
}

private func fourCC(_ format: OSType) -> String {
    let bytes = (0..<4).map { UInt8((format >> UInt32(24 - $0 * 8)) & 0xff) }
    return String(bytes: bytes, encoding: .ascii) ?? String(format)
}

/// Integer BT.601 full-range conversion; used only at sampled HUD points.
func fullRangeRGB(y: Int, cb: Int, cr: Int) -> (r: Int, g: Int, b: Int) {
    let d = cb - 128, e = cr - 128
    return (
        min(255, max(0, y + ((359 * e) >> 8))),
        min(255, max(0, y - ((88 * d + 183 * e) >> 8))),
        min(255, max(0, y + ((454 * d) >> 8)))
    )
}

private final class PixelReader {
    private enum Storage {
        case bgra(base: UnsafeMutableRawPointer, stride: Int)
        case yuv420(
            yBase: UnsafeMutableRawPointer, yStride: Int,
            uvBase: UnsafeMutableRawPointer, uvStride: Int
        )
    }

    let width: Int
    let height: Int
    private let buffer: CVPixelBuffer
    private let storage: Storage
    private let sx: Double
    private let sy: Double

    init?(_ buffer: CVPixelBuffer) {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard format == kCVPixelFormatType_32BGRA ||
              format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }

        switch format {
        case kCVPixelFormatType_32BGRA:
            guard let base = CVPixelBufferGetBaseAddress(buffer) else {
                CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
                return nil
            }
            storage = .bgra(base: base, stride: CVPixelBufferGetBytesPerRow(buffer))
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            guard CVPixelBufferGetPlaneCount(buffer) == 2,
                  let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
                  let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else {
                CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
                return nil
            }
            storage = .yuv420(
                yBase: yBase, yStride: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                uvBase: uvBase, uvStride: CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            )
        default:
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            return nil
        }

        self.buffer = buffer
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
        sx = Double(width) / referenceWidth
        sy = Double(height) / referenceHeight
    }

    deinit { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

    var layoutAccepted: Bool {
        let expected = referenceWidth / referenceHeight
        let actual = Double(width) / Double(height)
        return width >= 1180 && height >= 820 && abs(actual - expected) / expected <= 0.06
    }

    func icon(_ slot: Int) -> IconFeatures {
        let center = skillCenters[slot]
        var histogram = [Int](repeating: 0, count: 256)
        var sum = 0
        var total = 0
        let step = max(2, Int((4 * min(sx, sy)).rounded()))
        var dy = -62
        while dy <= 62 {
            var dx = -62
            while dx <= 62 {
                if dx * dx + dy * dy <= 62 * 62 {
                    let point = pixel(center.x + Double(dx), center.y + Double(dy))
                    let value = luma(point.x, point.y)
                    histogram[value] += 1
                    sum += value
                    total += 1
                }
                dx += step
            }
            dy += step
        }
        let target = max(1, Int((Double(total) * 0.9).rounded()))
        var cumulative = 0
        var q90 = 0
        for value in 0..<256 {
            cumulative += histogram[value]
            if cumulative >= target { q90 = value; break }
        }
        return IconFeatures(
            mean: total > 0 ? Double(sum) / Double(total) : 0,
            q90: Double(q90),
            ring: ringCoverage(center)
        )
    }

    func arc(_ slot: Int) -> ArcFeatures {
        let center = skillCenters[slot]
        var edges: [Double] = []
        var yellowBins = 0
        var bins = 0
        var whiteSamples = 0
        var totalSamples = 0
        for angle in Swift.stride(from: 112, through: 248, by: 3) {
            let radians = Double(angle) * Double.pi / 180
            let cosine = cos(radians), sine = sin(radians)
            var strongest = 0.0
            var yellow = false
            for radius in Swift.stride(from: 72, through: 126, by: 4) {
                let x = center.x + Double(radius) * cosine
                let y = center.y + Double(radius) * sine
                strongest = max(strongest, radialEdge(x: x, y: y, cosine: cosine, sine: sine))
                let point = pixel(x, y)
                let (r, g, b) = color(x: point.x, y: point.y)
                let low = min(r, min(g, b)), high = max(r, max(g, b))
                if low > 145 && high - low < 65 { whiteSamples += 1 }
                totalSamples += 1
                if r > 150 && g > 140 && r - b > 25 && g - b > 20 && abs(r - g) < 100 {
                    yellow = true
                }
            }
            edges.append(strongest)
            yellowBins += yellow ? 1 : 0
            bins += 1
        }
        edges.sort()
        return ArcFeatures(
            edge: edges.isEmpty ? 0 : edges[edges.count / 2],
            power: bins > 0 ? Double(yellowBins) / Double(bins) : 0,
            white: totalSamples > 0 ? Double(whiteSamples) / Double(totalSamples) : 0
        )
    }

    func linkFill(_ slot: Int) -> Double {
        let columns = linkColumns[slot]
        let topLeft = pixel(columns.0, 652)
        let bottomRight = pixel(columns.1, 659)
        guard bottomRight.x > topLeft.x, bottomRight.y > topLeft.y else { return 0 }
        let needed = max(1, Int((2 * sy).rounded()))
        var filled = 0
        var total = 0
        for x in topLeft.x...bottomRight.x {
            var hits = 0
            for y in topLeft.y...bottomRight.y {
                let (r, g, b) = color(x: x, y: y)
                let low = min(r, min(g, b)), high = max(r, max(g, b))
                if low > 145 && high - low < 65 { hits += 1 }
            }
            filled += hits >= needed ? 1 : 0
            total += 1
        }
        return total > 0 ? Double(filled) / Double(total) : 0
    }

    func partyValid() -> Bool {
        var visible = 0
        for columns in linkColumns {
            let topLeft = pixel(columns.0, 661)
            let bottomRight = pixel(columns.1, 672)
            guard bottomRight.x > topLeft.x, bottomRight.y > topLeft.y else { continue }
            var cyan = 0
            var total = 0
            for x in Swift.stride(from: topLeft.x, through: bottomRight.x, by: 2) {
                for y in Swift.stride(from: topLeft.y, through: bottomRight.y, by: 2) {
                    let (r, g, b) = color(x: x, y: y)
                    if g > 110 && b > 120 && r < 140 && g - r > 35 && b - r > 45 { cyan += 1 }
                    total += 1
                }
            }
            if total > 0 && Double(cyan) / Double(total) > 0.08 { visible += 1 }
        }
        return visible >= 2
    }

    private func ringCoverage(_ center: (x: Double, y: Double)) -> Double {
        var hits = 0
        var total = 0
        for angle in Swift.stride(from: 0, to: 360, by: 3) {
            let radians = Double(angle) * Double.pi / 180
            let cosine = cos(radians), sine = sin(radians)
            var strongest = 0.0
            for radius in Swift.stride(from: 57, through: 76, by: 4) {
                strongest = max(strongest, radialEdge(
                    x: center.x + Double(radius) * cosine,
                    y: center.y + Double(radius) * sine,
                    cosine: cosine, sine: sine
                ))
            }
            hits += strongest > 12 ? 1 : 0
            total += 1
        }
        return total > 0 ? Double(hits) / Double(total) : 0
    }

    private func radialEdge(x: Double, y: Double, cosine: Double, sine: Double) -> Double {
        let point = pixel(x, y)
        let gx = Double(luma(point.x + 1, point.y) - luma(point.x - 1, point.y))
        let gy = Double(luma(point.x, point.y + 1) - luma(point.x, point.y - 1))
        return abs(gx * cosine + gy * sine)
    }

    private func pixel(_ x: Double, _ y: Double) -> (x: Int, y: Int) {
        (
            min(width - 2, max(1, Int((x * sx).rounded()))),
            min(height - 2, max(1, Int((y * sy).rounded())))
        )
    }

    private func luma(_ x: Int, _ y: Int) -> Int {
        let (r, g, b) = color(x: x, y: y)
        return (r + g + b) / 3
    }

    private func color(x: Int, y: Int) -> (Int, Int, Int) {
        switch storage {
        case let .bgra(base, stride):
            let pointer = base.advanced(by: y * stride + x * 4).assumingMemoryBound(to: UInt8.self)
            return (Int(pointer[2]), Int(pointer[1]), Int(pointer[0]))
        case let .yuv420(yBase, yStride, uvBase, uvStride):
            let yPointer = yBase.advanced(by: y * yStride + x).assumingMemoryBound(to: UInt8.self)
            let uvPointer = uvBase.advanced(by: (y / 2) * uvStride + (x / 2) * 2)
                .assumingMemoryBound(to: UInt8.self)
            return fullRangeRGB(y: Int(yPointer[0]), cb: Int(uvPointer[0]), cr: Int(uvPointer[1]))
        }
    }
}

