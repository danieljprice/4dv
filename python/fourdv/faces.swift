// Face and body tracking for `fourdv multicam --align-faces` (macOS, Apple Vision).
//
//   swift faces.swift STEP VIDEO...
//
// Samples each video every STEP seconds and prints JSON {video: [{t, face, body}]},
// where face/body are [x, y, w, h] boxes normalised to the upright frame
// (origin top left), the largest detection in that frame, or null.
import AVFoundation
import Foundation
import Vision

/// Vision orientation that makes the decoded frames upright, from the track transform.
func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
    switch Int((atan2(t.b, t.a) * 180 / .pi).rounded()) {
    case 90: return .right
    case -90: return .left
    case 180, -180: return .down
    default: return .up
    }
}

/// Vision box (normalised, origin bottom left) as [x, y, w, h] with origin top left.
func topLeft(_ r: CGRect) -> [Double] {
    [Double(r.minX), Double(1 - r.maxY), Double(r.width), Double(r.height)]
}

func largest<T: VNDetectedObjectObservation>(_ obs: [T]?) -> [Double]? {
    (obs ?? []).max { $0.boundingBox.width * $0.boundingBox.height
                      < $1.boundingBox.width * $1.boundingBox.height }.map { topLeft($0.boundingBox) }
}

func track(_ path: String, step: Double) async throws -> [[String: Any]] {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    guard let video = try await asset.loadTracks(withMediaType: .video).first else { return [] }
    let orient = orientation(try await video.load(.preferredTransform))
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    output.alwaysCopiesSampleData = false
    reader.add(output)
    reader.startReading()
    var samples: [[String: Any]] = []
    var next = 0.0
    while let sample = output.copyNextSampleBuffer() {
        let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        guard t >= next, let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
        next = t + step
        let faces = VNDetectFaceRectanglesRequest()
        let bodies = VNDetectHumanRectanglesRequest()
        bodies.upperBodyOnly = false
        try VNImageRequestHandler(cvPixelBuffer: pixels, orientation: orient).perform([faces, bodies])
        samples.append(["t": t, "face": largest(faces.results) ?? NSNull(),
                        "body": largest(bodies.results) ?? NSNull()])
    }
    return samples
}

let args = CommandLine.arguments
guard args.count >= 3, let step = Double(args[1]) else {
    FileHandle.standardError.write(Data("usage: swift faces.swift STEP VIDEO...\n".utf8))
    exit(2)
}
var result: [String: Any] = [:]
for path in args.dropFirst(2) {
    result[path] = try await track(path, step: step)
}
print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
