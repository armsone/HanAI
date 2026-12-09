import Foundation
import HanAI
import XCTest

final class VideoProtectedActionFixtureTests: XCTestCase {
    private struct File: Decodable {
        let hanAIProductVersion: String
        let cases: [Case]
    }
    private struct Case: Decodable {
        let id: String
        let durationSeconds: Double
        let frameCount: Int
        let similarityThreshold: Double
        let totalDurationBudgetSeconds: Double
        let candidates: [Candidate]
        let distances: [Distance]
        let shotBoundarySeconds: [Double]
        let protectedActions: [Action]
        let expect: Expect
    }
    private struct Candidate: Decodable {
        let index: Int
        let timeSeconds: Double
        let qualityScore: Double
    }
    private struct Distance: Decodable {
        let firstIndex: Int
        let secondIndex: Int
        let distance: Double
    }
    private struct Action: Decodable {
        let timeSeconds: Double
        let isLoud: Bool
        let isSharpTransient: Bool
    }
    private struct Segment: Decodable {
        let start: Double
        let end: Double
        let anchors: [Int]
        let `protected`: [Int]
    }
    private struct Expect: Decodable {
        let selectedFrameIndices: [Int]
        let segments: [Segment]
        let omittedSegmentFrameIndices: [Int]
        let invalidProtectedActionIndices: [Int]
    }

    func testSharedProtectedActionFixture() throws {
        let url = Fixtures.rootDirectory.appendingPathComponent("video/protected-actions.json")
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        XCTAssertEqual(file.hanAIProductVersion, HanAIVersion.product)
        for testCase in file.cases {
            let result = VideoHighlightSelector.select(
                candidates: testCase.candidates.map {
                    VideoFrameCandidate(index: $0.index, timeSeconds: $0.timeSeconds, qualityScore: $0.qualityScore)
                },
                distances: testCase.distances.map {
                    ImagePairDistance(firstIndex: $0.firstIndex, secondIndex: $0.secondIndex, distance: $0.distance)
                },
                durationSeconds: testCase.durationSeconds,
                configuration: VideoHighlightConfiguration(
                    frameCount: testCase.frameCount,
                    similarityThreshold: testCase.similarityThreshold,
                    totalDurationBudgetSeconds: testCase.totalDurationBudgetSeconds
                ),
                shotBoundarySeconds: testCase.shotBoundarySeconds,
                protectedActions: testCase.protectedActions.map {
                    VideoProtectedAction(timeSeconds: $0.timeSeconds, isLoud: $0.isLoud, isSharpTransient: $0.isSharpTransient)
                }
            )
            let expect = testCase.expect
            XCTAssertEqual(result.configurationErrors, [], testCase.id)
            XCTAssertEqual(result.selectedFrameIndices, expect.selectedFrameIndices, testCase.id)
            XCTAssertEqual(result.omittedSegmentFrameIndices, expect.omittedSegmentFrameIndices, testCase.id)
            XCTAssertEqual(result.invalidProtectedActionIndices, expect.invalidProtectedActionIndices, testCase.id)
            XCTAssertEqual(result.segments.count, expect.segments.count, testCase.id)
            for (actual, expected) in zip(result.segments, expect.segments) {
                XCTAssertEqual(actual.startSeconds, expected.start, accuracy: 1e-9, testCase.id)
                XCTAssertEqual(actual.endSeconds, expected.end, accuracy: 1e-9, testCase.id)
                XCTAssertEqual(actual.anchorIndices, expected.anchors, testCase.id)
                XCTAssertEqual(actual.protectedActionIndices, expected.protected, testCase.id)
            }
        }
    }
}
