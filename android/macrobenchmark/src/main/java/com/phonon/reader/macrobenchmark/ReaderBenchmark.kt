package com.phonon.reader.macrobenchmark

import android.content.Intent
import android.graphics.Point
import android.graphics.Rect
import android.os.Build
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import androidx.benchmark.macro.CompilationMode
import androidx.benchmark.macro.ExperimentalMetricApi
import androidx.benchmark.macro.FrameTimingMetric
import androidx.benchmark.macro.MacrobenchmarkScope
import androidx.benchmark.macro.Metric
import androidx.benchmark.macro.StartupMode
import androidx.benchmark.macro.StartupTimingMetric
import androidx.benchmark.macro.TraceMetric
import androidx.benchmark.macro.junit4.MacrobenchmarkRule
import androidx.benchmark.traceprocessor.TraceProcessor
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.io.File
import java.util.UUID

private const val TARGET = "com.phonon.reader.benchmark"
private const val ACTIVITY = "com.phonon.reader.benchmark.ReaderBenchmarkActivity"
private const val ITERATIONS = 5
private const val TOUCHES_PER_ITERATION = 10

@OptIn(ExperimentalMetricApi::class)
class ReaderBenchmark {
    @get:Rule
    val benchmark = MacrobenchmarkRule()

    @Test
    fun coldStartup() {
        benchmark.measureRepeated(
            packageName = TARGET,
            metrics = listOf(StartupTimingMetric()),
            compilationMode = CompilationMode.Full(),
            startupMode = StartupMode.COLD,
            iterations = ITERATIONS,
            setupBlock = { pressHome() }
        ) {
            startActivityAndWait(Intent().setClassName(TARGET, ACTIVITY))
        }
    }

    @Test
    fun readerUnderLocalSynthesis() {
        check(Build.SUPPORTED_ABIS.first() == "arm64-v8a") { "This workload requires a physical ARM64 device" }
        val responses = mutableListOf<Long>()
        val cadence = ScrollCadenceMetric()
        lateinit var previous: Point
        lateinit var next: Point
        lateinit var readerBounds: Rect
        lateinit var runId: String
        benchmark.measureRepeated(
            packageName = TARGET,
            metrics = listOf(FrameTimingMetric(), cadence),
            compilationMode = CompilationMode.Full(),
            iterations = ITERATIONS,
            setupBlock = {
                killProcess()
                runId = UUID.randomUUID().toString()
                startActivityAndWait(Intent().setClassName(TARGET, ACTIVITY).putExtra("benchmarkRun", runId))
                next = device.controlCenter("Next sentence")
                previous = device.controlCenter("Previous sentence")
                readerBounds = checkNotNull(device.wait(Until.findObject(By.pkg(TARGET).scrollable(true)), 10_000)) {
                    "The reader's scrollable text area is missing"
                }.visibleBounds
                waitForSpeech(runId)
                // Let the book-opening animation finish before injecting measured gestures.
                SystemClock.sleep(750)
            }
        ) {
            repeat(TOUCHES_PER_ITERATION) { index ->
                tap(if (index % 2 == 0) next else previous)
                SystemClock.sleep(200)
            }

            val x = readerBounds.centerX()
            val inset = readerBounds.height() / 6
            val bottom = readerBounds.bottom - inset
            val top = readerBounds.top + inset
            swipe(x, bottom, top)
            SystemClock.sleep(250)
            swipe(x, top, bottom)

            val records = device.benchmarkLog(runId)
                .filter { it.startsWith("response ") }
                .map { it.substringAfter("response ").split(' ').map(String::toLong) }
            assertEquals("Response marker count for $runId", TOUCHES_PER_ITERATION, records.size)
            assertEquals("Each touch changes the selected sentence", List(TOUCHES_PER_ITERATION) {
                if (it % 2 == 0) 1L else 0L
            }, records.map { it[0] })
            assertTrue("PCM production must advance while taps are measured", records.last()[3] > records.first()[2])
            responses += records.map { it[1] }
        }

        val outputDirectory = InstrumentationRegistry.getArguments().getString("additionalTestOutputDir")
            ?.let(::File)
            ?: checkNotNull(InstrumentationRegistry.getInstrumentation().targetContext.getExternalFilesDir(null))
        outputDirectory.mkdirs()
        outputDirectory.resolve("reader-input-response-ms.csv").writeText("iteration,touch,input_to_frame_commit_ms\n" +
            responses.mapIndexed { index, ms ->
                "${index / TOUCHES_PER_ITERATION + 1},${index % TOUCHES_PER_ITERATION + 1},$ms"
            }.joinToString("\n", postfix = "\n"))

        assertEquals(ITERATIONS * TOUCHES_PER_ITERATION, responses.size)
        assertTrue("Every touch must render in under 100 ms. Measured: $responses", responses.all { it in 0..<100 })
        assertEquals(ITERATIONS * 2, cadence.fps.size)
        assertTrue("Each continuous scroll must sustain at least 60 fps. Measured: ${cadence.fps}",
            cadence.fps.all { it >= 60.0 })
    }

    private fun MacrobenchmarkScope.waitForSpeech(id: String) {
        val deadline = SystemClock.uptimeMillis() + 30_000
        while (SystemClock.uptimeMillis() < deadline) {
            val messages = device.benchmarkLog(id)
            check(messages.none { it.startsWith("synthesis failed") }) { "Local model failed for $id" }
            if ("ready" in messages) return
            SystemClock.sleep(250)
        }
        error("No non-silent PCM from the local model for $id. Check model provisioning and logcat.")
    }

    private fun UiDevice.benchmarkLog(id: String): List<String> =
        executeShellCommand("logcat -d -s -v raw PhononBenchmark:I").lineSequence()
            .filter { it.startsWith("$id ") }
            .map { it.removePrefix("$id ") }
            .toList()

    private fun UiDevice.controlCenter(label: String): Point {
        val node = checkNotNull(wait(Until.findObject(By.pkg(TARGET).desc(label)), 10_000)) {
            "Reader control is missing: $label"
        }
        return Point(node.visibleCenter)
    }

    private fun tap(point: Point) {
        val down = SystemClock.uptimeMillis()
        inject(down, MotionEvent.ACTION_DOWN, point.x, point.y, sync = true)
        inject(down, MotionEvent.ACTION_UP, point.x, point.y, sync = true)
    }

    private fun swipe(x: Int, startY: Int, endY: Int) {
        val down = SystemClock.uptimeMillis()
        inject(down, MotionEvent.ACTION_DOWN, x, startY, sync = true)
        val durationMs = 1_600L
        var elapsed = SystemClock.uptimeMillis() - down
        while (elapsed < durationMs) {
            val y = startY + ((endY - startY) * elapsed / durationMs).toInt()
            inject(down, MotionEvent.ACTION_MOVE, x, y, sync = false)
            SystemClock.sleep(8)
            elapsed = SystemClock.uptimeMillis() - down
        }
        inject(down, MotionEvent.ACTION_UP, x, endY, sync = true)
    }

    private fun inject(down: Long, action: Int, x: Int, y: Int, sync: Boolean) {
        val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
        val event = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, x.toFloat(), y.toFloat(), 0)
        try {
            event.source = InputDevice.SOURCE_TOUCHSCREEN
            assertTrue("Could not inject a touchscreen event", automation.injectInputEvent(event, sync))
        } finally {
            event.recycle()
        }
    }
}

/** Measures new app frames during active swipes, using compositor presentation on API 31+. */
@OptIn(ExperimentalMetricApi::class)
private class ScrollCadenceMetric : TraceMetric() {
    val fps = mutableListOf<Double>()

    override fun getMeasurements(captureInfo: Metric.CaptureInfo, traceSession: TraceProcessor.Session): List<Metric.Measurement> {
        val frames = if (captureInfo.apiLevel >= 31) {
            """
                SELECT DISTINCT display.ts + display.dur AS finish
                FROM actual_frame_timeline_slice app
                JOIN process ON process.upid = app.upid
                JOIN actual_frame_timeline_slice display
                    ON display.display_frame_token = app.display_frame_token AND display.surface_frame_token IS NULL
                WHERE process.name = '$TARGET'
                    AND app.surface_frame_token > 0 AND app.present_type != 'Dropped Frame'
                    AND display.dur > 0
            """
        } else {
            // FrameTimeline does not exist on API 29–30. Use actual RenderThread frame finishes.
            """
                SELECT DISTINCT slice.ts + slice.dur AS finish
                FROM slice
                JOIN thread_track ON thread_track.id = slice.track_id
                JOIN thread USING (utid)
                JOIN process USING (upid)
                WHERE process.name = '$TARGET' AND thread.name = 'RenderThread'
                    AND slice.name GLOB 'DrawFrame*' AND slice.dur > 0
            """
        }
        val windows = traceSession.query(
            """
                WITH frames AS ($frames),
                pcm AS (
                    SELECT counter.ts, counter.value
                    FROM counter JOIN counter_track ON counter.track_id = counter_track.id
                    WHERE counter_track.name = 'Phonon synthesized PCM samples'
                )
                SELECT
                    (COUNT(frames.finish) - 1) * 1e9 / (MAX(frames.finish) - MIN(frames.finish)) AS fps,
                    (SELECT MAX(value) - MIN(value) FROM pcm
                        WHERE pcm.ts BETWEEN gesture.ts AND gesture.ts + gesture.dur) AS samples
                FROM slice gesture
                LEFT JOIN frames ON frames.finish BETWEEN gesture.ts AND gesture.ts + gesture.dur
                WHERE gesture.name = 'Phonon scroll gesture' AND gesture.dur > 1000000000
                GROUP BY gesture.id ORDER BY gesture.ts
            """
        ).toList()
        check(windows.size == 2) { "Expected two continuous scroll traces, found ${windows.size}" }
        val rates = windows.map { row -> checkNotNull(row.nullableDouble("fps")) { "No measured frames in scroll window" } }
        val audioSeconds = windows.map { row ->
            val samples = checkNotNull(row.nullableDouble("samples")) { "No PCM counters in scroll window" }
            check(samples > 0) { "Real PCM production must advance during each swipe" }
            samples / 24_000
        }
        fps += rates
        val label = if (captureInfo.apiLevel >= 31) "scrollPresentedFps" else "scrollRenderThreadFps"
        return listOf(Metric.Measurement(label, rates), Metric.Measurement("scrollSynthesizedAudioSeconds", audioSeconds))
    }
}
