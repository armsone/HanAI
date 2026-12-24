import AVFoundation
import Foundation
import Vision

// Local-only, sequential decoding: every decoded frame receives a row, including
// missing poses. Unlike time-seeking, this neither repeats nor skips source frames.
// Usage: swift scan_every_frame.swift INPUT OUTPUT.jsonl
let args = CommandLine.arguments
guard args.count == 3 else { fatalError("usage: scan_every_frame.swift INPUT OUTPUT.jsonl") }
let asset = AVAsset(url: URL(fileURLWithPath: args[1]))
guard let track = asset.tracks(withMediaType: .video).first else { fatalError("no video track") }
let reader = try AVAssetReader(asset: asset)
let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
])
output.alwaysCopiesSampleData = false
reader.add(output)
guard reader.startReading() else { fatalError("video reader could not start") }
let destination = URL(fileURLWithPath: args[2])
guard !FileManager.default.fileExists(atPath: destination.path) else {
    fatalError("output already exists; choose a fresh analysis path")
}
FileManager.default.createFile(atPath: destination.path, contents: nil)
let file = try FileHandle(forWritingTo: destination)
defer { try? file.close() }
let transform = track.preferredTransform
let orientation: CGImagePropertyOrientation
if transform.b > 0.9 { orientation = .right }
else if transform.b < -0.9 { orientation = .left }
else if transform.a < -0.9 { orientation = .down }
else { orientation = .up }
var previousGrid: [Double]?
var frameCount = 0
var validPoseCount = 0
var poseErrorCount = 0

func joint(_ observation: VNHumanBodyPoseObservation,
           _ name: VNHumanBodyPoseObservation.JointName) -> VNRecognizedPoint? {
    guard let p = try? observation.recognizedPoint(name), p.confidence >= 0.35 else { return nil }
    return p
}

while let buffer = output.copyNextSampleBuffer() {
    try autoreleasepool {
        guard let pixels = CMSampleBufferGetImageBuffer(buffer) else {
            throw NSError(domain: "FrameAnalysis", code: 1)
        }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
        var row: [String: Any] = ["frame": frameCount, "time": time, "poseStatus": "missing"]
        // Full-frame grayscale statistics are observation features, not app-grid equivalents.
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixels)
        let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        var grid: [Double] = []
        for y in 0..<64 {
            for x in 0..<48 {
                let offset = (y * height / 64) * bytesPerRow + (x * width / 48) * 4
                let blue = Double(base[offset]) * 0.114
                let green = Double(base[offset + 1]) * 0.587
                let red = Double(base[offset + 2]) * 0.299
                grid.append((blue + green + red) / 255.0)
            }
        }
        var cells: [Double] = []
        for yCell in 0..<8 {
            for xCell in 0..<8 {
                let y = min(height - 1, (yCell * height + height / 2) / 8)
                let x = min(width - 1, (xCell * width + width / 2) / 8)
                let offset = y * bytesPerRow + x * 4
                let blue = Double(base[offset]) * 0.114
                let green = Double(base[offset + 1]) * 0.587
                let red = Double(base[offset + 2]) * 0.299
                cells.append((blue + green + red) / 255.0)
            }
        }
        row["cells"] = cells
        CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
        row["brightness"] = grid.reduce(0, +) / Double(grid.count)
        if let previousGrid {
            let changes = zip(grid, previousGrid).map { abs($0 - $1) }
            row["frameDifference"] = changes.reduce(0, +) / Double(changes.count)
            row["changedFraction"] = Double(changes.filter { $0 >= 0.1 }.count) / Double(changes.count)
        }
        previousGrid = grid
        do {
            let request = VNDetectHumanBodyPoseRequest()
            try VNImageRequestHandler(cvPixelBuffer: pixels, orientation: orientation).perform([request])
            row["bodyCount"] = request.results?.count ?? 0
            // Do not fabricate a single-person stream when multiple people are detected.
            if let observations = request.results, observations.count == 1 {
                let body = observations[0]
                let shoulders = [joint(body, .leftShoulder), joint(body, .rightShoulder)].compactMap { $0 }
                let hips = [joint(body, .leftHip), joint(body, .rightHip)].compactMap { $0 }
                let wrists = [joint(body, .leftWrist), joint(body, .rightWrist)].compactMap { $0 }
                let singleWristUsable = wrists.count == 1 && wrists[0].confidence >= 0.55
                    && (joint(body, .leftElbow) != nil || joint(body, .rightElbow) != nil)
                if shoulders.count + hips.count >= 3, !shoulders.isEmpty, !hips.isEmpty,
                   wrists.count == 2 || singleWristUsable, body.confidence >= 0.50 {
                    func average(_ points: [VNRecognizedPoint]) -> (Double, Double) {
                        let count = Double(points.count)
                        return (points.reduce(0) { $0 + Double($1.location.x) } / count,
                                points.reduce(0) { $0 + Double($1.location.y) } / count)
                    }
                    let shoulder = average(shoulders)
                    let hip = average(hips)
                    let hand = average(wrists)
                    let axisX = shoulder.0 - hip.0
                    let axisY = shoulder.1 - hip.1
                    let scale = hypot(axisX, axisY)
                    if scale >= 0.04 {
                        let unitX = axisX / scale
                        let unitY = axisY / scale
                        let rx = hand.0 - hip.0
                        let ry = hand.1 - hip.1
                        row["poseStatus"] = "valid"
                        row["handX"] = (rx * unitY - ry * unitX) / scale
                        row["handY"] = (rx * unitX + ry * unitY) / scale
                        row["coreX"] = hip.0
                        row["coreY"] = hip.1
                        row["bodyScale"] = scale
                        let points = shoulders + hips + wrists
                        row["confidence"] = points.reduce(0) { $0 + Double($1.confidence) } / Double(points.count)
                        validPoseCount += 1
                    }
                }
            }
        } catch {
            row["poseStatus"] = "error"
            poseErrorCount += 1
        }
        try file.write(contentsOf: JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]))
        try file.write(contentsOf: Data([10]))
        frameCount += 1
        if frameCount % 300 == 0 {
            print("frames=\(frameCount) seconds=\(String(format: "%.1f", time)) validPose=\(validPoseCount) errors=\(poseErrorCount)")
        }
    }
}
guard reader.status == .completed else { fatalError("video decoding incomplete") }
print("completed frames=\(frameCount) validPose=\(validPoseCount) poseErrors=\(poseErrorCount)")
