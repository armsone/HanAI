import Foundation

// Offline observation replay, not an app recording or an accuracy benchmark.
// Known exported-clip boundaries are supplied explicitly, never inferred as shots.
struct ObservedFrame: Decodable {
    let time: Double
    let cells: [Double]
    let poseStatus: String
    let handX: Double?
    let handY: Double?
    let coreX: Double?
    let coreY: Double?
    let bodyScale: Double?
    let confidence: Double?
    var sample: GolfSwingPoseSample? {
        guard poseStatus == "valid", let handX, let handY, let coreX, let coreY,
              let bodyScale, let confidence else { return nil }
        return .init(time: time, handX: handX, handY: handY, coreX: coreX,
                     coreY: coreY, bodyScale: bodyScale, confidence: confidence)
    }
}
struct ObservedAudio: Decodable {
    let time: Double
    let rms: Double
    let peak: Double
    let crossingRate: Double
}
struct ObservedClip: Decodable {
    let index: Int
    let start: Double
    let end: Double
    let label: String
}

func motionSample(_ frame: ObservedFrame, _ previous: ObservedFrame) -> GolfSwingVisualSample {
    let differences = zip(frame.cells, previous.cells).map { abs($0 - $1) }
    let sorted = differences.sorted()
    let global = (sorted[31] + sorted[32]) / 2
    let residuals = differences.map { max(0, $0 - global * 0.65) }
    let widespread = Double(differences.filter { $0 >= max(0.025, global * 1.8) }.count) / 64
    var best = 1
    var local = 0.0
    for (region, column) in [0, 2, 4].enumerated() {
        let values = (1...6).flatMap { row in (column..<(column + 4)).map { residuals[row * 8 + $0] } }
        let top = values.sorted(by: >).prefix(10)
        let value = top.reduce(0, +) / Double(top.count) * 4
        if value > local { local = value; best = region }
    }
    let total = residuals.reduce(0, +)
    let concentration = total > 0.0001 ? residuals.sorted(by: >).prefix(16).reduce(0, +) / total : 0
    let brightness = abs(frame.cells.reduce(0, +) - previous.cells.reduce(0, +)) / 64
    return .init(time: frame.time, localMotion: min(1, local), globalMotion: min(1, global * 4),
                 widespreadMotion: widespread, concentration: min(1, concentration),
                 brightnessChange: brightness, dominantRegion: best)
}

@main struct ReplaySession {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 5 else { fatalError("usage: replay FRAMES AUDIO LABELS OUTPUT") }
        let decoder = JSONDecoder()
        let lines = try String(contentsOfFile: args[1], encoding: .utf8).split(separator: "\n")
        let frames = try lines.map { try decoder.decode(ObservedFrame.self, from: Data($0.utf8)) }
        let audio = try decoder.decode([ObservedAudio].self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let clips = try decoder.decode([ObservedClip].self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))
        var results: [[String: Any]] = []
        for clip in clips {
            var motion = GolfSwingMotionAnalyzer()
            var pose = GolfSwingPoseAnalyzer()
            var putt = GolfPuttStrokeAnalyzer()
            var body = GolfSwingBodyTracker()
            var lastVisual: ObservedFrame?
            var lastPoseTime = -Double.infinity
            var lastPoseConfidence = 0.0
            var poseSignal: GolfSwingPoseSignal?
            var retainedMotion: GolfSwingMotionSignal?
            var baseline = 0.008
            var recent = 0.008
            var events: [[String: Any]] = []
            var states: [[String: Any]] = []
            let segment = frames.filter { $0.time >= clip.start && $0.time < clip.end }
            let sounds = audio.filter { $0.time >= clip.start && $0.time < clip.end }
            var cursor = 0
            for sound in sounds {
                while cursor < segment.count && segment[cursor].time <= sound.time {
                    let frame = segment[cursor]; cursor += 1
                    if lastVisual == nil || frame.time - lastVisual!.time >= 0.10 - 0.0001 {
                        if let lastVisual {
                            let signal = motion.observe(motionSample(frame, lastVisual))
                            if signal.isImpactWindow { retainedMotion = signal }
                        }
                        lastVisual = frame
                    }
                    if frame.time - lastPoseTime >= 0.20 - 0.0001, let sample = frame.sample {
                        lastPoseTime = frame.time
                        lastPoseConfidence = sample.confidence
                        body.observe(sample)
                        poseSignal = pose.observe(sample)
                        let stroke = putt.observe(sample)
                        states.append(["time": frame.time, "phase": pose.phase.rawValue,
                                       "confidence": sample.confidence, "puttPhase": stroke.phase.rawValue])
                    } else if frame.sample == nil && frame.time - lastPoseTime > 0.35 {
                        pose.reset(); putt.reset(); poseSignal = nil; lastPoseConfidence = 0
                    }
                }
                let metrics = AudioImpactMetrics(rms: sound.rms, peak: sound.peak, crossingRate: sound.crossingRate)
                let oldRecent = recent
                let weight = sound.time - clip.start < 2 ? 0.04 : 0.012
                let clamped = min(metrics.impactScore, max(0.004, baseline * 1.35))
                baseline = baseline * (1 - weight) + max(0.002, clamped) * weight
                recent = recent * 0.72 + max(0.002, metrics.impactScore) * 0.28
                let decision = AudioImpactClassifier.detectImpact(metrics: metrics, baseline: baseline,
                                                                  previousRecentLevel: oldRecent, sensitivity: .automatic)
                var current = motion.currentSignal(at: sound.time)
                if !current.isImpactWindow, let retainedMotion,
                   GolfSwingFusionPolicy.motionAlignmentWindow.contains(sound.time - (retainedMotion.impactTime ?? 0)) {
                    current = retainedMotion
                }
                let requiresPose = poseSignal != nil && sound.time - lastPoseTime <= 0.35
                    && lastPoseConfidence >= 0.72 && poseSignal!.phase != .seekingAddress
                let fused = GolfSwingFusionPolicy.shouldTrigger(decision: decision, metrics: metrics, motion: current,
                    pose: poseSignal, referenceTime: sound.time, requiresPoseConfirmation: requiresPose,
                    hasRecentVisualFrame: lastVisual != nil && sound.time - lastVisual!.time <= 0.35,
                    isInsideReadyPromptWindow: false,
                    hasRecentTrackedBody: body.hasRecentTrackedBody(at: sound.time))
                if decision.isTriggered || fused {
                    events.append(["time": sound.time, "audio": decision.isTriggered, "fused": fused,
                        "motionPhase": current.phase.rawValue, "posePhase": poseSignal?.phase.rawValue ?? "missing",
                        "peak": sound.peak, "crossingRate": sound.crossingRate])
                }
            }
            results.append(["index": clip.index, "label": clip.label, "events": events, "poseStates": states,
                            "validFrames": segment.filter { $0.sample != nil }.count])
        }
        let data = try JSONSerialization.data(withJSONObject: ["clips": results], options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: args[4]))
        for result in results {
            let events = result["events"] as! [[String: Any]]
            let fused = events.filter { $0["fused"] as? Bool == true }.count
            print("clip=\(result["index"]!) label=\(result["label"]!) audio=\(events.count) fusedWindows=\(fused) poseFrames=\(result["validFrames"]!)")
        }
    }
}
