package com.hanai.core

import com.hanai.core.fixtures.Fixtures
import com.hanai.core.fixtures.JsonObject
import com.hanai.core.fixtures.bool
import com.hanai.core.fixtures.double
import com.hanai.core.fixtures.doubles
import com.hanai.core.fixtures.int
import com.hanai.core.fixtures.obj
import com.hanai.core.fixtures.objects
import com.hanai.core.fixtures.string
import org.junit.Assert.assertEquals
import org.junit.Test

/** Swift `VideoProtectedActionFixtureTests`와 같은 fixture를 검증한다. */
class VideoProtectedActionFixtureTest {
    private fun JsonObject.ints(key: String): List<Int> = doubles(key).map { it.toInt() }

    @Test
    fun sharedProtectedActionFixture() {
        val file = Fixtures.loadPath("video/protected-actions.json")
        assertEquals(HanAIVersion.product, file.string("hanAIProductVersion"))
        for (testCase in file.objects("cases")) {
            val id = testCase.string("id")
            val result = VideoHighlightSelector.select(
                candidates = testCase.objects("candidates").map {
                    VideoFrameCandidate(it.int("index"), it.double("timeSeconds"), it.double("qualityScore"))
                },
                distances = testCase.objects("distances").map {
                    ImagePairDistance(it.int("firstIndex"), it.int("secondIndex"), it.double("distance"))
                },
                durationSeconds = testCase.double("durationSeconds"),
                configuration = VideoHighlightConfiguration(
                    frameCount = testCase.int("frameCount"),
                    similarityThreshold = testCase.double("similarityThreshold"),
                    totalDurationBudgetSeconds = testCase.double("totalDurationBudgetSeconds")
                ),
                shotBoundarySeconds = testCase.doubles("shotBoundarySeconds"),
                protectedActions = testCase.objects("protectedActions").map {
                    VideoProtectedAction(it.double("timeSeconds"), it.bool("isLoud"), it.bool("isSharpTransient"))
                }
            )
            val expect = testCase.obj("expect")
            assertEquals(id, emptyList<VideoHighlightConfigurationError>(), result.configurationErrors)
            assertEquals(id, expect.ints("selectedFrameIndices"), result.selectedFrameIndices)
            assertEquals(id, expect.ints("omittedSegmentFrameIndices"), result.omittedSegmentFrameIndices)
            assertEquals(id, expect.ints("invalidProtectedActionIndices"), result.invalidProtectedActionIndices)
            val expectedSegments = expect.objects("segments")
            assertEquals(id, expectedSegments.size, result.segments.size)
            for ((actual, expected) in result.segments.zip(expectedSegments)) {
                assertEquals(id, expected.double("start"), actual.startSeconds, 1e-9)
                assertEquals(id, expected.double("end"), actual.endSeconds, 1e-9)
                assertEquals(id, expected.ints("anchors"), actual.anchorIndices)
                assertEquals(id, expected.ints("protected"), actual.protectedActionIndices)
            }
        }
    }
}
