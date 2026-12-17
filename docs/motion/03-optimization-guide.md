# Phonon Reader motion optimization guide

Phase 3 · v1 · host audit at `deebdf3` · engineering recommendations and qualification procedure

**Release position.** Keep the native reader, selection, transport and document authority. Admit a moving proxy only for a measured renderer, layout and load combination. Start with a fixed indicator on unknown configurations. Qualify the flat path first, then projection where appropriate. No host has passed the device gates in this guide. All budgets below are proposed acceptance limits. The reference code runs outside the apps.

Read the [behavior contract](01-motion-specification.md), [integration blueprint](02-integration-blueprint.md), [tokens](motion-tokens.v1.json), [schema](motion-tokens.v1.schema.json), [fixtures](motion-fixtures.v1.json) and [scalar verifier](verify_motion.py) together. Phase 1 governs semantics. The two most important integration corrections are the iPadOS 27 scene API gate and the distinction between selecting a scan and starting speech on it.

## 1. Make three decisions at different times

### Policy before resource selection

Resolve the authoritative unit and native gesture owner first. Preserve every page, including empty scans. Invalid geometry yields to native input. Never take a system edge, ink, link, selection, pan, pinch or assistive gesture. Keep Previous/Next, keyboard and accessible actions live. Movement preferences apply across library, flight, turn, follow, scrub, palette and bookmark.

1. Combine system, app, injected and environment restrictions with logical OR. Disabled animations or scale zero means **Reduced Motion**. Show a fixed target or boundary, retain direct thumb and release thresholds, change content immediately on approval, expose actual saved state, replace marks and minimally reveal the active line instantly. No fade, tilt, spring, follow travel or header rule. Keep enabled tactile feedback independent. A live restriction drops layers now, retains logical held input and resolves an already released decision once. Re-enabling affects future requests. Never write an accessibility setting in response to load.
2. Speech and native scrolling never turn a leaf. Jumps and continuous-section commands follow §5 of Phase 1. Zoom/pan owns direct input, explicit steps exchange in place. For a leaf, fit visual PDF or real fixed pagination permits projection. Reflow, split, flat preference and repeats cap geometry at flat. Both split panes share one sign, progress, release and ticket. Freeze the initiating width. Fit, clip and budget each pane separately. A missing neighbor is a boundary, never a paper candidate.
3. Consult the measured capability table for OS/API, renderer/driver, output, scale, stage size, split, power and voice backend. Require safe immutable source, correct crop, working color and timings at the offered cadence. A shader flag, GPU name, screen maximum or API level cannot qualify a path. For a new combination use a conservative qualified subset or fixed controls until measured.

### Latch on acquisition, before drawing

Snapshot source anchor, revision, window, generation, binding, layout, fractional registration, input epoch, candidate ticket, policy, **geometry/timing family**, renderer, memory reservation and placeholder status. Evaluate in order. The first viable path wins.

| Path | Required at acquisition | Fallback |
|---|---|---|
| Projected | Allowed geometry, both fitted plates, qualified homography and bands, no pressure latch, all caps met | Flat |
| Flat | Valid current and adjacent plates, tested translation, clips and linear bands, caps met | Flat with labeled paper |
| Flat with paper | Safe source and lightweight neutral paper with known real title/page, both within caps | Fixed tracking |
| Fixed tracking | No safe source or affordable moving pair. Keep live reader, fixed target label, release once | Only a safe, budgeted in-place exchange may follow acknowledgment, 120 ms Blend. Protected content, failed qualification, critical pressure or no safe exchange use immediate live replacement |
| Reduced | Strongest live preference | No transition even with spare capacity |

A failed or late preparation cannot promote the transaction. Catch preserves the latch. Crossing zero revokes the old neighbor ticket and frees its slot after last use. For the other side use an already available valid plate or a label on reserved paper within the same geometry. Never hold three plates while waiting for retirement. If no safe representation survives, follow the emergency rule below. A delayed resource can replace a registered placeholder at rest over 100 ms Blend, or sharpen an already registered page immediately. Reject obsolete results even after undo or a return to the same index.

**Keep timing independent of rendering cost.** A tier is an implementation of the selected geometry. CA, Metal, Canvas, GPU, CPU, shader and cached-strip variants of the same family must produce identical timestamps, velocity, dispatch and navigation. v1 explicitly gives different completion clocks to projected and flat leaves. Choose the family once before tracking. Changing quality never changes its clock. Forcing a common duration across the two geometries would require revising the upstream tokens and fixtures. Compare their release decisions and targets on equivalent traces, and their timing against their own tokens. A catch between the two mathematical endpoints can legitimately reach a different state. Fixed/reduced paths have no settle or catch interval.

- Feed every ordered real sample, including coalesced and stationary lift, into the same core before coalescing paints. Deduplicate equal timestamps last-wins. Use double precision, logical U and monotonic microseconds. Fit x against time over the inclusive last 80 ms, zero for fewer than two points, span <12 ms, invalid slope or ≥64 ms stationary. Store raw positions independently of saturation. Subtract slop once, rebase at saturation, use exact zero without a deadband. With frozen binding s and travel L=0.78W, use j=clamp(j₀−s·dx/L,−1,1), p=|j| and v=clamp(−s·sign(j)·vx/L,−4,4).
- Apply Phase 1 §6 in order, ε=10⁻⁷ on thresholds. Cancel invalid, missing, zero and canceled input first, then v≤−0.85. Accept p≥0.05 with v≥1.2, or p≥0.24 with p+0.10v≥0.24. Otherwise return. Never rescale v by refresh, shader quality or animation scale. Use the verifier’s `settle` and `settle_sample` with zero aligned speed on forced cancel/retarget. At p=0.24, v=0, 1×, completion takes 269.6 ms projected or 211.6 ms flat. Fresh keys use 320/250 ms Travel. Repeat after 360 ms then every 150 ms with 120 ms flat Out.
- Positive M integrates nominal elapsed time as Σ(wall Δt/M). Rebase the time origin on scale changes, preserving curve phase and nominal spring state. On a simultaneous spring retarget convert the pre-change wall derivative into the new nominal units as in Phase 2. Compute spring snap by continuous first threshold entry, capped at hard end, once per retarget. Keep velocity, slop, dwell, repeat, status and playback clocks unscaled. Test 1→2→0.5→0 mid-settle, during press and while held.

### Runtime feedback and recovery

Use one governor per window and an aggregate process memory counter. Monitor only while work is due. D is the expected interval for that presentation opportunity from the OS or compositor. Refresh changes start a new sample epoch. Never use the last slow frame as the new nominal D. Reset interval history on output migration, pause, occlusion, idle, discontinuity and transaction start. Count only distinct consecutive presentations during continuously changing turns. Exclude repeated callbacks, motionless drags, static pending screens and intentional rate changes from missed-frame counts. If only wake/submit timings exist, use those as conservative warning signals with a separate provenance field. They cannot certify presentation.

| Signal | Active transaction | Subsequent admission |
|---|---|---|
| Low power, serious thermal, memory warning, audio low-water warning or **two consecutive intervals strictly >1.5D** | Keep geometry and clock. Stop unrelated decoration and preparation, coalesce to latest pose, lower preferred callback demand if useful. Never enqueue catch-up frames | Latch at most flat, retain harder caps. A single interval exactly 1.5D breaks the slow streak |
| Clear | Keep the current latch | Require ≥2,000 ms continuously clear **and** a successfully completed flat transaction with measured intervals, no missed deadlines, stale frames or pressure, finishing after that threshold. Recheck caps next acquisition. A cancel, fixed path, idle timeout or missing telemetry cannot promote. New pressure resets eligibility |
| Critical thermal/memory, threatened audio starvation, device/context loss or unsafe layer | Invalidate visual generation immediately, remove proxies, retire resources safely. Retain a valid held gesture logically. Resolve a released destination exactly once, keep any dispatch ticket already consumed. Never invent a success | Use fixed mode while critical. On clearance start with qualified flat under the same recovery rule. A failed backend needs a fresh probe and qualification first |

Use Apple ProcessInfo power/thermal notifications and mobile memory warnings, Android power saver and [PowerManager thermal callbacks](https://developer.android.com/reference/android/os/PowerManager) from API 29 (severe → flat, critical or worse → fixed), allocation failures and lifecycle signals. On Linux use available profile, thermal, memory and audio telemetry. Unknown sensors stay unknown. Never poll an idle window to qualify recovery. The [executable governor](check_policy.py) takes prequalified costs or `None`. Its caller serializes valid intervals, passes failures as unsuccessful, handles emergency removal and epoch resets, and supplies monotonic times. It does not perform model actions.

## 2. Own resources and deadlines explicitly

**Proposed hard limits per process**, summed across windows, including outstanding retirement. MiB means 2²⁰ bytes. Use the minimum of these limits, backend texture/atlas constraints and available measured headroom after the live document, voice, OCR, system reserve and normal swapchain. Decline a reservation if the bound cannot be established. Never evict playback buffers or force collection to fit.

| Host | Motion-owned peak total / GPU subset | Max raster edge | Max submitted motion frames |
|---|---:|---:|---:|
| macOS | 96 / 64 MiB | 4096 px | 2 |
| iPadOS | 64 / 48 MiB | 4096 px | 2 |
| Android | 48 / 32 MiB, 24 / 16 MiB on low-RAM devices | 4096 px, low-RAM 2048 | 2 |
| Linux GPUI | 64 / 48 MiB | 4096 px | 2 |
| Qt raster | 48 / 0 MiB app-owned GPU textures | 4096 px | 1 pending paint |

These limits govern app-controlled allocations and submissions. The platform can retain additional buffers. Measure those separately against the same no-motion baseline. Count each unique backing once in total and GPU-visible storage also against GPU cap. Include pinned images, aligned rows, staging copies, atlas growth, uploads, auxiliary targets, layers, masks, depth if any, extra drawable pools, uniforms and unreclaimed generations. Framework-owned hidden copies require a measured conservative allowance. Do not equate RSS, bitmap length, GPU virtual size and physical residency. A new full-screen Metal layer can exhaust the allowance on its own.

- For each axis use ceil(max·ρ)−floor(min·ρ) with the captured fractional origin. Check finite positive dimensions and checked integer multiply/add before allocating. Estimate each allocation from actual aligned stride × height × samples × copies plus mip levels where present. Two tightly packed 2048×2732 RGBA8 plates cost 42.6875 MiB before any copies. Doubling both axes quadruples cost. Switching to translation alone saves no plate bytes.
- At most current and one candidate viewport per visible pane, one pending candidate job per window, no whole chapters or speculative layout, OCR, PDF render, WebKit navigation, file read, network, model command or persistent preview cache. Prefer immutable already fitted data. Allow bounded off-main conversion of ready in-memory pixels only. A scrub can use a cached thumbnail after 100 ms. Never wait on it. Reserve even a paper label's storage. Prebuild geometry, paths, masks, normalized light strips and pipelines outside the frame loop. Keep a single glyph layer for theme changes.
- Require matching document, layout, crop, rotation, scale key and exact anchor. Proposed preview floor is one sample per U **and** ≥0.75 of live pixels per axis, capped at actual source detail. Reject a low-detail thumbnail masquerading as a page. If text, strokes or annotations lose registration or authored color, prefer paper for the candidate or fixed state for the source. Never use a preview as final content.
- The UI owner drains events, reduces once in order, emits one-use effects and schedules at most one wake. Workers own cancellable preparation. The renderer consumes immutable snapshots, reuses scratch storage and releases on completion. Reject a frame unless both generation and pose sequence match. The audio callback never locks on UI/GPU work, allocates motion data or waits for a fence. Yield CPU, GPU and memory to narration first, especially during local inference and existing user-requested OCR.

```text
# Scheduling pseudocode. One mailbox per window, with an atomic latest pose.
input(sample):
    reduceOrdered(sample)                    # retain all real velocity samples
    if visibleValueChanged: requestOnce()
wake(now, prediction, epoch):
    if epoch != activeEpoch: return
    armed = false
    drainDeliveredEventsAndDueEndpoints(now) # may consume a dispatch ticket
    if visible and dirtyOrChanging:
        pose = sampleAnalytic(max(now, prediction))
        if pose != submitted: replaceLatest(pose)
        if freeSlot.tryAcquire(): submitLatestIfCurrentOrReleaseSlot()
    if visible and changing: requestOnce()
finished(slot):
    retireReferences(slot)
    if visible and newerPoseWaiting: requestOnce()
```

Keep logical deadlines for release endpoint, status, repeat and dwell separate from rendering. A predicted endpoint is visual only. Stop callbacks on a held still pose, static loading, pending acknowledgment, hidden surface or rest. On detach cancel deadlines, release capture, revoke stale jobs and detach the frame source. Resume from current authority with a new epoch. Count zero motion ticks even when factual playback or worker events continue.

## 3. Platform implementation notes

### Apple · one driver per visible window

[AppleMotion.swift](AppleMotion.swift) replaces array-built matrices with scalar CATransform3D coefficients, updates a stationary mask and coalesces frame requests. Use a weak owner in its tick closure, call `stop()` before changing hosts and on detach, and stop or pause on deactivation. The caller owns the complete stage transaction, disabled implicit actions, zero-anchor, y-down coordinates, full-size bounds, base surface, lighting, clipping and exact endpoint teardown. Never animate the PDF view, scroll container or text layout. A failed link uses fixed mode.

- **macOS.** [Package.swift](../../macos/Package.swift) sets macOS 14. [NSWindow.displayLink](https://developer.apple.com/documentation/appkit/nswindow/displaylink%28target%3Aselector%3A%29) is available at that floor. Use it in common run-loop modes and remeasure backing scale, range and stage on screen changes. A window off all displays can stop receiving callbacks. A separately backported target below 14 must availability-gate this path and use a tested legacy driver or fixed updates. No backport is assumed. Avoid the iOS-only generic initializer and legacy preferred FPS setter. Use [preferredFrameRateRange](https://developer.apple.com/documentation/quartzcore/cadisplaylink/preferredframeraterange) on 14+. [PDFPageImagePipeline](../../macos/Sources/ReaderWorkspaceUI/PDFPageImagePipeline.swift) has a generation and active expected identity for live work. Do not displace it for a preview. Replace the independent 400 ms [header keyframe](../../macos/Sources/ReaderWorkspaceUI/WorkspaceSectionHeaderBar.swift) and [cover animations](../../macos/Sources/ReaderLibraryUI/LibraryMotion.swift) on shared paths. Preserve [AppModel.shiftSection](../../macos/Sources/ReaderState/AppModel.swift) session checks and active narration restart across awaits.
- **iPadOS.** [Deployment begins at 18](../../ipad/project.yml). Phase 2’s [UIWindowScene.displayLink](https://developer.apple.com/documentation/uikit/uiwindowscene/displaylink%28target%3Aselector%3A%29) is **27+**. With earlier runtimes use [scene.screen.displayLink(withTarget:selector:)](https://developer.apple.com/documentation/uikit/uiscreen/displaylink%28withtarget%3Aselector%3A%29) and rebuild on display migration. An older SDK must omit the unknown scene symbol at compile time. Handle nil. Remove the 230 ms push in [PageViews](../../ipad/App/PageViews.swift) and competing [shelf rotations](../../ipad/App/LibraryView.swift). Match expected document, page, transaction and native event origin across delayed PDFKit notifications. The synchronous updating flag alone is insufficient. Preserve PencilKit coordinates, zoom and WKWebView fragments. Use [the section turn command](../../ipad/App/ReaderModel.swift) for section authority.
- **Adaptive cadence.** Begin with the default range. For eligible high-motion direct manipulation, try a hint from min(60, ceiling) to ceiling, preferred ceiling, only when measured sustainable. Ceiling is the lower of current screen capability and qualified cadence. Relax it for small transitions, constrained power and concurrent speech. Reconsider on output or policy change. Sample the [target timestamp](https://developer.apple.com/documentation/quartzcore/cadisplaylink/targettimestamp), log target minus timestamp and time left until deadline separately. Neither proves presentation. Align event uptime to the media clock with paired reads. [Apple’s ProMotion guidance](https://developer.apple.com/documentation/quartzcore/optimizing-iphone-and-ipad-apps-to-support-promotion-displays) describes variable pacing and the iPhone-specific plist opt-in. No phone key is required here. Test fixed-rate, ProMotion, capped and external displays. Never lock a reader to 120 Hz.
- **CA first, Metal by qualification.** Use immutable contents, correct contentsScale, one stationary clip and isolated bands. Reject implicit fades, layer-tree rebuilding, changing rasterization caches, live blur and extra offscreen passes. Verify premultiplied linear sRGB and authored art against readback. If needed, qualify a single Metal pass with the Phase 2 homogeneous quad, preserved clip w, original UVs, clamped sampling and screen-space light bands. Cache pipeline, queue, sampler and static buffers per device. Reserve two uniform slots and no more than two app submissions. Acquire a slot without waiting. Get the drawable late on the render owner, handle nil, present once, release the slot and pinned textures on command completion or any pre-submit failure. Do not block main/audio on [nextDrawable](https://developer.apple.com/documentation/quartzcore/cametallayer/nextdrawable%28%29) or waitUntilCompleted. [Apple’s resource synchronization guide](https://developer.apple.com/documentation/metal/synchronizing-cpu-and-gpu-work) explains reuse hazards. A dedicated [CAMetalDisplayLink](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink) can replace the stage driver on supported systems including macOS 14+. Never drive the same surface with both or leave an MTKView loop running. Compare [presentedTime](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime) when available against submission and audio. Keep Metal optional under MLX load.

### Android · API 29+ ARM64

[Build configuration](../../android/app/build.gradle.kts) targets SDK 36. The shipping reader uses Compose over Canvas. [ReaderScreen](../../android/app/src/main/java/com/phonon/reader/ui/screens/ReaderScreen.kt) currently consumes horizontal drags, launches snap work per movement and can fire feedback before navigation. [Spatial3DMotion](../../android/app/src/main/java/com/phonon/reader/ui/motion/Spatial3DMotion.kt) includes 880 px/s and sensor tilt. Replace these paths with a single ordered reducer. Keep zoom, text and nested scroll ownership. Avoid duplicate consumers, per-delta jobs, and sensor registration for the shared jacket. [PhononShaders](../../android/app/src/main/java/com/phonon/reader/ui/shaders/PhononShaders.kt) already has API guards and a suspended mode, alongside ambient and full-rate loops. Suspend unrelated clocks during navigation and silent reading. A running transport alone need not repaint a static page.

- **29–32 and common baseline.** Cache immutable fitted bitmaps, destination and clip RectF, Matrix, FloatArray(9), Paint and linear strips by layout/scale/theme. Apply Phase 2’s density-conjugated matrix and clip **before** concat. Test hardware and software Canvas independently. Start with translation unless actual perspective, linear blending and budgets pass. Keep bitmap, path, brush, coroutine and closure creation out of draw. Exclude PDF rendering, text measurement, bitmap readback, software access to hardware bitmaps and repeated uploads from the frame loop. Keep two slots pinned until renderer references retire. Track [allocationByteCount](https://developer.android.com/reference/android/graphics/Bitmap#getAllocationByteCount()) and separate texture copies.
- **33+.** Gate construction, class references and use of [AGSL RuntimeShader](https://developer.android.com/develop/ui/views/graphics/agsl) behind a version-specific adapter and tested accelerated target. Cache per owner, set uniforms only, qualify first-use compilation outside input and verify tagged colors, premultiplication and output transfer against the linear reference. Use it for the bounded bands or measured single composite. Reject compile errors or unqualified output before acquisition. [Skia runtime effects](https://skia.org/docs/user/sksl/) participate in a larger graphics pipeline. AGSL availability proves neither Vulkan selection nor speed.
- **GLES and Vulkan.** HWUI owns the graphics backend for this reader. Keep HWUI/Skia in charge of context, command recording, presentation and fencing. Record the observed pipeline with a trace. Exercise supported GLES-backed and Vulkan-backed devices without forcing a global renderer setting. For a future explicit pass, separately probe [GLES version/extensions](https://developer.android.com/develop/ui/views/graphics/opengl/about-opengl), GL_MAX_TEXTURE_SIZE, FBO completeness, precision, renderable linear formats and EGL loss, or [Vulkan runtime support](https://developer.android.com/games/develop/vulkan/native-engine-support), graphics/present queues, image limits, formats, memory types, surface recreation and device loss. Reuse static geometry and two fenced frame records. No glFinish, queue-wide idle waits or independent render loop. Prefer the qualified Canvas fallback on any failed check.
- **High density and OLED.** Size for actual window pixels, including cutouts, folding and split changes. Reduce preview density before allocating, with the floor in §2. Limit the leaf to one opaque base, clipped top and narrow bands. Cull covered base pixels only with a verified seam-free opaque top. Fold wash into the face where qualified. Skip zero-width bands, full-stage saveLayer, redundant backgrounds, blur, animated grain, additive glows and idle bright sweeps. Do not invert PDFs, crush dark detail, flash white paper, move text to prevent burn-in or force a theme. Compare matched light/dark, near-black gradients, brightness and area on OLED and LCD. Inspect 1 U edges, banding, motion smearing and legibility. Measure panel power separately. [Android overdraw](https://developer.android.com/topic/performance/rendering/overdraw) and [layer compositing](https://developer.android.com/develop/ui/compose/graphics/draw/modifiers) explain the extra work.

```kotlin
// Integration pseudocode. A stable UI owner has one conflated wake channel.
// scratch and plates belong to the layout generation.
LaunchedEffect(owner) {
    lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
        for (ignored in owner.wakes) {
            withFrameNanos { frame ->
                owner.drainAndReduceAtUptime()
                if (owner.sampleIntoScratch(frame)) owner.drawRevision.intValue++
                if (owner.visibleAndChanging()) owner.requestOnce()
            }
        }
    }
}
Modifier.drawWithCache {
    val scratch = owner.scratchFor(size, density)
    onDrawBehind {
        owner.drawRevision.intValue  // read only in draw
        drawIntoCanvas { owner.paintCurrent(it.nativeCanvas, scratch) }
    }
}
```

Map the frame epoch to uptime with paired readings, compare pointer history in its own epoch, and scale time once. Keep the [draw read out of composition and layout](https://developer.android.com/develop/ui/compose/performance/phases). Cancel outstanding work on stop and discard stale wake epochs on resume.

**Scan acceptance block.** [PlaybackController.setPosition](../../android/app/src/main/java/com/phonon/reader/playback/PlaybackController.kt) writes position, then can call playFrom while playing. startSentence can report no readable text before it updates the section identity, and the playable branch can write the same position again. Require one guarded visual selection and persistence operation, with independent speech result. Verify a playing A→empty B actually displays, stores and acknowledges B when narration fails. Never infer success from the database alone or seek to the next playable section to satisfy a page turn.

### Linux · separate GPUI and legacy Widgets

[GPUI manifest](../../gpui/crates/phonon-gpui/Cargo.toml) enables Wayland, X11 and runtime shaders. The [lockfile](../../gpui/Cargo.lock) resolves gpui_platform_linux and gpui_renderer_wgpu 0.3.0. Inspect the actual adapter and surface. Installed Vulkan headers or a working GL utility prove no specific GPUI renderer. Test Intel and AMD Mesa, NVIDIA proprietary, integrated/discrete and hybrid migration, software and remote sessions where available. Record device, driver, compositor, XWayland versus native X11, scale and output refresh. Keep software or unqualified drivers fixed until a flat test passes.

- [app.rs](../../gpui/crates/phonon-gpui/src/app.rs) requests frames for several broad states. A second background loop calls notify when motion is enabled even without a change. [launch_intro.rs](../../gpui/crates/phonon-gpui/src/launch_intro.rs) returns 140 ms in its quiet case. Retain launch behavior and necessary worker polling. Remove idle art invalidation and park motion deadlines until work arrives. Keep GPUI window mutation on its owner. Render once per requested frame, with logical time from Instant. A paint error revokes the proxy. In [state.rs](../../gpui/crates/phonon-gpui/src/state.rs) select_section mutates indices before persistence and playback, and can return Ok for an invalid request. Guard identity and bounds before invoking it, verify actual state after success **and** partial failure, and never retry navigation from paint.
- The existing cached_image helper decodes PNG on a miss and stores the result. Never call it for a new preview during paint. In the resolved [GPUI window source](https://docs.rs/crate/gpui/0.3.0/source/src/window.rs), paint_image clips an axis-aligned image, snaps bounds and rounds atlas subregions. paint_surface is Apple-only. Use the flat path below with one immutable RenderImage per available plate and a valid frame index. Test fractional scaling for disappearing sub-texel slivers, clip gaps and atlas growth. Drop transient images through Window::drop_image after last use, never shared library art. Keep the Phase 2 inverse mapper for offline goldens. Avoid per-frame decoding, CPU warping, atlas insertion or fake page art. A custom wgpu projection needs its own surface integration and color, retirement and latency gate.
- **Wayland.** Let GPUI own frame requests and surface commits. [wl_surface.frame](https://wayland.freedesktop.org/docs/html/apa.html#protocol-spec-wl_surface-request-frame) gives scheduling feedback. Use [presentation-time feedback](https://wayland.app/protocols/presentation-time) when available to correlate commit IDs, presented/discarded events and compositor clock. Never run a polling loop behind an occluded surface. **X11.** Verify compositor and output independently. Use correlated Present completion telemetry when exposed, distinguish skipped updates and compositor redirection, and validate scanout externally where uncertain. Keep unclassified wheel, touchpad momentum and synthesized input native on both. Gate announcements on actual AccessKit/AT-SPI delivery and retain keyboard alternatives.
- **Qt 6.5+** [Widgets and Multimedia](../../desktop/CMakeLists.txt) have no required 3D surface. Use a clipped transparent-to-input sibling, cached premultiplied QImages and QPainter translation with explicit raster source and logical target. A projective QTransform needs measured approval. Preserve [reader_view.cpp](../../desktop/reader_view.cpp) selection and native scrollbar. [shiftSection](../../desktop/main_window.cpp) handles playing/buffering after navigate stops playback. Match selected unit and delayed worker image independently. Use one QElapsedTimer and a visible-only single-shot precise timer targeting the next deadline. [update(region) coalesces paint](https://doc.qt.io/qt-6/qwidget.html#update), avoid synchronous repaint and timer accumulation. [X11 pixelDelta is unreliable](https://doc.qt.io/qt-6/qwheelevent.html#pixelDelta). Keep wheel scrolling native.
- **No display or device.** Run scalar tests, synthetic CPU plates and Qt offscreen where the plugin is installed. GPUI’s normal executable calls open_window, and its demo backend supplies test data and simulated services. A missing adapter cannot be repaired by choosing a flat scene inside an unavailable window. Report the GUI unsupported, offer an installed Qt raster build explicitly or retain a nonvisual test run. Never infer presentation, accessibility, energy or GPU performance from Xvfb/offscreen. [Mesa’s software GL flag](https://docs.mesa3d.org/envvars.html#envvar-LIBGL_ALWAYS_SOFTWARE) does not establish a software Vulkan adapter.

```text
# Linux paint pseudocode. Construct identity, buffers and bands once outside paint.
if stale(key, sequence): return
if q == 0 or q == 1: drawOnlyCorrespondingPlate(); return
paintBase(stage)
paintCachedCastStrip(edge, clipToStage)
shifted = stage.translated(-binding * q * W, 0)
# GPUI paint_image(topClip, shifted, ..., top.clone(), 0, false)
# Qt save → setClipRect(topClip) → drawImage(shifted, image, image.rect()) → restore
if drawClippedTopFailed(): reportLossOnce(key); return
paintCachedFlatEdgeInsideTop(edge)
```

## 4. Close Phase 2 handoff risks

These are proposed interpretations and release tests for [Phase 2 §8](02-integration-blueprint.md#8-phase-1-ambiguities-and-phase-3-decisions). Validate with asynchronous delivery and two independent windows.

| Case | Decision and blocking assertion |
|---|---|
| Catch, missed frame and tie | Use analytic pose at delivered event timestamp before an unconsumed endpoint. Same admissible region and native priority as fresh acquisition, no new pointer slop. Clear velocity. Compare first post-catch pose to analytic j and log last presented j separately. On a deliberately skipped frame report the visible gap, never rewind an already consumed dispatch. Require ≤0.001 error against analytic pose and no backward jump on an on-time stationary catch. Exact endpoint ties go to commit |
| Direct input | Trackpad direct-end with real motion includes it, reliable stationary end includes its real sample. For proven direct-only phase-less streams wait 80 ms then use last actual sample, no artificial lift. Verify both natural scroll settings, wheel exclusion and inertia per backend. If uncertain disable that acquisition. On PDFKit and Compose require a second finger after claim to clear the overlay and hand off to pinch without navigation. Disable that touch path until demonstrated |
| Direction and reversal | Exact zero releases the neighbor. No epsilon dead zone. Attempted next tint at free edge, previous at binding, linear radial foil. Preserve captured pose and q on reversal. A new return measures a flat jacket. If the ID or measured rectangle changes mid-flight, discard invalid geometry, finish the valid requested route without further travel and restore focus. For initially missing or <75% visible sources use the specified 140 ms exchange |
| Authority and focus | Enter Pending and consume the dispatch ticket before calling the model. Serialize one latest explicit intent, absolute jump supersedes steps, newer authoritative navigation revokes stale writes at the model boundary. Announce/focus once when accepted identity has a registered accessible live route. A decorative placeholder never announces a page. After 120 ms expose static loading. Distinguish rejection, stale acknowledgment and renderer failure after success. Only rejection restores current authoritative content with a safe 100 ms Blend. No duplicate announcement, haptic or bookmark write |
| Audio and asynchronous content | Canceled pause preserves exact source fragment and pause. Accepted navigation follows each host’s ordinary transport behavior, including a transition to stopped. Never force play to restore a paused flag. Freeze proxy marks, reveal latest audible identity on cancel, revoke on audible unit change. For scan B require actual page B with no guessed mark, then reject its stale OCR after C. Verify visual page-to-unit identity even with zero chunks. Register live geometry before swapping, invalidate tickets on resize/revision and restore line offset or page-space center plus zoom |
| Linux and accessibility | No mandatory projection, haptic or precision trackpad where unavailable. Verify named controls, keyboard, focus and a single announcement with VoiceOver, TalkBack or Orca. If native delivery fails, report the accessibility gap and block claiming parity. Test contrast, theme retarget, static controls and live Reduce Motion with every backend |

## 5. Measure against the same workload

**The following targets are proposals. Device measurements are pending.** Apply each row separately by OS, hardware, driver, power mode, offered cadence, renderer and voice. A failed row caps that configuration. Record unsupported or unobservable measurements as unmeasured. Re-run using external instrumentation where necessary. Do not average away a slow device.

| Configuration | p95 main-thread motion work / GPU motion work | p95 input→first changed presentation | Jank / dropped | Active CPU increase | Silent idle power increase |
|---|---:|---:|---:|---:|---:|
| macOS 14 and current, fixed and adaptive, integrated and external | ≤0.30D / 0.50D | ≤2D | ≤1% / ≤0.5% | ≤15 pp | ≤2% |
| iPadOS 18 and current, base and ProMotion, full and split | ≤0.30D / 0.50D | ≤2D | ≤1% / ≤0.5% | ≤15 pp | ≤2% |
| Android 29–30, 31–32, 33+, low-RAM and dense OLED | ≤0.40D / 0.55D | ≤2D | ≤2% / ≤1% | ≤20 pp | ≤3% |
| GPUI Wayland and X11 separately | ≤0.40D / 0.55D | ≤2D | ≤2% / ≤1% | ≤20 pp | ≤3% |
| Qt Widgets raster Wayland and X11 separately | ≤0.55D including paint / no app GPU pass | ≤3D | ≤3% / ≤1% | ≤30 pp | ≤3% |

- D is local to the expected frame. 60, 90 and 120 Hz would allow about 16.67, 11.11 and 8.33 ms respectively. Use offered deadlines per frame, including variable cadence. Aim for the next available frame. Compute nearest-rank p50/p95/p99 and maxima for input event→owner→submit→first changed presentation, separately for drag, button response and endpoint. Record physical touch→photon separately. No unforced ≥100 ms interaction stall. Require on-time endpoint within one offered interval of analytical end, no early model commit. Record dispatch→ack and ack→registered content separately, including loading and rejection. Do not bill intentional settle, asset wait or key dwell as input latency.
- Jank = distinct due visual frames missing their intended presentation deadline / due visual frames. Drops = submitted unique motion frames discarded or superseded before display / submitted motion frames. Also count missed opportunities with no submission, intervals >1.5D, longest streak, stale presents and OS jank classifications separately. Deduplicate mirrored surfaces and callbacks, exclude intentional stillness. No consecutive slow pair in a qualified nominal run. Forced stress must trigger §1 fallback. If the compositor cannot identify discards, report a separate video-derived estimate, never a fabricated zero.
- Enforce §2 memory limits including peak GPU bytes. After 100 alternating cycles require zero owned transient plates, jobs and submissions at rest, no growing retained atlas or bitmap count and settled motion-attributed bytes within 1 MiB of warmed baseline after 60 s. Require zero motion-requested layouts, OCR, rasterizations, shader compilations and full-size allocations per steady frame. Inspect allocation stacks for recurring scratch allocations. Allow no motion-triggered GC pause. Target ≤2 full-stage-equivalent opaque face draws plus bands, no third full-stage effect pass in a leaf.
- Measure process tree CPU as 100 × CPU seconds / wall seconds, one core = 100%. Compare percentage points to a matched no-proxy build executing the same model commands at the same times. Record render and worker loads separately. Idle means silent reader after settling, no input, network, export or synthesis. Over five minutes require **zero motion wakes, frame requests, paints and submissions**, ≤0.5 pp incremental CPU and the power delta above, using equal screen-on brightness, content, refresh policy, radios and audio route. Compare joules per wall second. Record energy-impact scores separately. Repeat three paired trials with order alternated. If meter noise spans the limit, mark inconclusive. Also test paused, minimized, hidden, static loading and reduced states.
- Use physical optimized builds with symbols, stable thermal start and the same synthetic files, hashes, voice, worker count and speed. For each configuration run a cold first interaction separately, warm for 30 s, then ≥3 paired runs of ≥100 turns and ≥1,000 due frames each, recording per-run gates. Include catches, cancellations, key repeats, flight reversal, scrub, theme, bookmark, hover and resize. Repeat with existing user-initiated OCR under load. Record noninstrumented controls. Reject new serious/severe thermal transitions versus baseline, stop at critical. Require no more than 10% p95 frame-work regression in minutes 26–30 versus 1–5 at matched cadence and tier. Report downshifts separately.
- **Offline playback gate on every supported host.** Provision a real local voice and verify hashes, disable remote fallback, disconnect external networking while preserving required local IPC, verify selected backend and non-silent output. Use the same repeated passage in the [iPad profiling protocol](../ipad-pro-profiling.md). Test ten cold starts, ≥50 warm starts and 30 min sustained 1× per supported profile. Capture Play→first non-silent PCM, actual audio render and audible output separately. Require zero unintended underruns, stale audio, unexpected network attempts, dropped position changes or duplicate starts. Require active synthesis wall time / generated audio seconds <1 sustained, excluding deliberate backpressure, and warm p95 first-render regression ≤10% against matched baseline. Log intentional navigation stops separately. Compare audible sentence identity to marks at every transition, initial mark by the next available frame after the trusted event. Missing real output or underrun telemetry blocks continuity claims.

## 6. Capture and replay runbook

Use synthetic content. Record commit, binary hash, token/fixture hashes, OS, hardware, driver, display, scale, power, temperature, renderer, path and fallback reason, model and test IDs with every trace. Keep device traces private. Device procedures below require the corresponding machine and a future instrumented adapter. Use one heavy profiler per repetition. Verify application identity after every relaunch.

### Local reference checks

Run from repository root. The Swift commands below target an Apple Silicon Mac and Xcode with the 27 SDKs.

```sh
python3 -B docs/motion/verify_motion.py
python3 -B docs/motion/check_policy.py
out=$(mktemp -d)
xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors -target arm64-apple-macosx14.0 \
  docs/motion/AppleMotion.swift docs/motion/AppleMotionChecks.swift -o "$out/check"
"$out/check"
xcrun --sdk iphoneos swiftc -swift-version 6 -warnings-as-errors -target arm64-apple-ios18.0 \
  -typecheck docs/motion/AppleMotion.swift
```

Executed here with Swift 6.4.4. The Python verifier passed 12 releases, five velocity traces, five curves, four spring samples, geometry, inversion, gradient, RTL rail and the 60/90/120 Hz timing checks at 0.5×, 1× and 2×. Its cadence loop uses one 3D release. The four extra policy tests cover caps, latching, strict slow threshold, recovery and irregular timing across both families using the shared sampler. [Swift checks](AppleMotionChecks.swift) compiled and ran on macOS against three projected fixtures and 404 fractional-stage free-edge and mask cases. The driver type-checked for iOS 18. No display-link runtime, raster comparison, app build or physical benchmark is implied. Other code blocks marked pseudocode are integration sketches.

### Adapter replay and image gates

1. Inject relative microsecond input, model, resource, wake and presentation clocks through the same reducer used by the product. Record per event and pose the event time, delivery time, expected D, prediction, actual presentation or provenance, input sequence, epoch, source/candidate IDs, p/j/v/g, M, tier, generation, consumed ticket, ack, live registration, focus, announcement, haptic, persistence, audio-run and OCR counts. Use fixed-size trace buffers, no text content. Send all events with the same timestamp in recorded order, endpoint wins ties. Keep dispatch and predicted presentation distinct.
2. Run all scalar rows in both bindings where applicable, with common sample timestamps and 60/90/120, alternating 8.33/16.67 ms, duplicate, skipped and late frames. Replay both sides of a catch at endpoint ±1 µs, just under/at thresholds, 80 ms holds, key repeat, release at saturation, reversals and two-window races. Simulate 1.5D exactly then two 1.51D intervals, pressure clearing at 1,999/2,000 ms, dirty/canceled recovery, critical mid-drag and mid-ack. Demand exact decisions, target IDs and counts, progress error ≤0.001, geometry ≤0.5 U, angle ≤0.1°, opacity and proposed linear RGBA channel error ≤0.01, Bézier x residual ≤0.00001.
3. Drive all four JSON `hostScenarios` against each real adapter. Scan A→B→C has two dispatches, ignores stale OCR. Rotation while held leaves paused fragment f in A with zero dispatches. Reduced after release reaches B once and an old callback does nothing. External C wins pending B without announcing B, retrying or restoring A. The Python verifier does **not** execute these. Add failed book load, deleted return jacket, split and zoom changes, selection, pen, web link, focus loss, one-unit boundary and no-motion idle. Count zero preview side effects and one live route.
4. Render asymmetric corner labels, registration lines, rotated crop, transparent edge, tiny text and annotation through both directions and bindings at q=0, 0.25, 0.5, 0.75, 1 on 1000×800 U and 731.25×815.5 U, including fractional density. Read back linear pixels before display encoding. Compare edge location, independent fits, complementary next/previous, clipping, projected midpoint and gradient fixture. Inspect both sides of seams, no flipped letters, diagonal line, residual wash, missing stroke or doubled text. Repeat in live PDF and EPUB, including wide-gamut art and dynamic contrast. Record any backend failing color as unqualified.

### macOS and iPadOS

Attach to the running optimized native process. Select its PID from Activity Monitor on Mac or the device inventory on iPad. Use the signed Release setup in [iPad profiling](../ipad-pro-profiling.md) and a current PID for the [helper](../profile-ipad.sh). Only run templates listed for the chosen destination.

```sh
xcrun xctrace list templates
xcrun xctrace list devices
trace_dir=$(mktemp -d)
xcrun xctrace record --attach "$MAC_PID" --template 'Animation Hitches' \
  --time-limit 90s --output "$trace_dir/hitches.trace"
xcrun xctrace export --input "$trace_dir/hitches.trace" --toc --output "$trace_dir/toc.xml"
xcrun devicectl device info processes --device "$IPAD_UDID" --search Phonon
./docs/profile-ipad.sh "$IPAD_UDID" "$PHONON_PID" 'Animation Hitches' 90s
```

In Instruments correlate OSSignposter intervals for input, pose, dispatch, ack, live draw, audio fill and retirement with Animation Hitches commits and render stalls. Repeat with Time Profiler for main/worker contention, SwiftUI for body invalidations, Allocations generations and VM Tracker for resident growth. Use Metal System Trace for queue gaps and contention, GPU capture’s resource list for texture sizes, Audio System Trace for starvation and Power Profiler where supported, unplugged for mobile energy. Sample ProcessInfo thermal changes and battery mode. Use an external calibrated power meter if joules are unavailable. For missed or unobserved presentations use ≥240 fps synchronized video with an input marker and visible pose sequence, report ±one camera interval and increase sampling rate if ambiguity crosses a gate.

[Device smoke](../ipad-pro-profiling.md#run-the-optimized-device-smoke-test) mutes its mixer and times scheduling. [iPad performance notes](../../ipad/PERFORMANCE.md) distinguish CPU audio.cpp from MLX Metal. Compare each independently. The [desktop worker benchmark](../../backend/scripts/benchmark_reader.py) runs via `(cd backend && .venv/bin/python scripts/benchmark_reader.py)` with a cached model. It covers pipe/JSON round trips and excludes sound and GUI timing. Simulator and worker results cannot qualify presentation or audio.

### Android

Follow [Android verification](../../android/VERIFICATION.md#offline-macrobenchmark) for JDK 17, a dedicated physical ARM64 device, English labels and both hash-checked Gradium files after any clean. Capture the live app separately from connected tests, which can remove their test packages.

```sh
(cd android && ./gradlew :macrobenchmark:connectedBenchmarkAndroidTest)
adb shell dumpsys display > display.txt
adb shell dumpsys thermalservice > thermal-before.txt
pkg=com.phonon.reader
adb shell dumpsys gfxinfo "$pkg" reset
adb shell perfetto -o /data/misc/perfetto-traces/reader.perfetto-trace \
  -t 60s -b 64mb -a "$pkg" sched freq idle am wm gfx view input
adb pull /data/misc/perfetto-traces/reader.perfetto-trace .
adb shell dumpsys gfxinfo "$pkg" framestats > frames.txt
adb shell dumpsys meminfo "$pkg" > memory.txt
adb shell dumpsys thermalservice > thermal-after.txt
adb shell dumpsys media.audio_flinger > audio.txt
```

Use [Perfetto](https://developer.android.com/topic/performance/tracing/command-line) to align app trace events with scheduling, CPU frequency, UI thread and RenderThread. Check buffer loss. The short command is a scheduling trace. For [FrameTimeline](https://perfetto.dev/docs/data-sources/frametimeline) on API 31+ use a Macrobenchmark trace or enable `android.surfaceflinger.frametimeline` in a full Perfetto config. In Trace Processor inspect expected and actual slices for the app layer, join display tokens, distinguish dropped surfaces, jank type and actual display end. On 29–30 report DrawFrame finishes as proxies, verify presentation externally. [FrameTimingMetric](https://developer.android.com/topic/performance/benchmarking/macrobenchmark-metrics) overrun requires API 31+. Frame-commit callbacks measure [submission](https://developer.android.com/reference/android/view/ViewTreeObserver#registerFrameCommitCallback(java.lang.Runnable)).

Use Android Studio CPU/System Trace and allocation recording, Layout Inspector recomposition counts, Developer options → Debug GPU overdraw, and [AGI System Profiler](https://developer.android.com/agi/sys-trace/system-profiler) on supported GPUs. Collect GPU counters, texture allocation ledger, GPU memory tracks where exposed and meminfo before, during peak and after retirement. Check Oboe/AudioTrack underrun deltas at the active output and correlate with actual rendered PCM. AudioFlinger dumps alone are insufficient. Use [Power Profiler](https://developer.android.com/studio/profile/power-profiler) rails where supported or an external meter.

[ReaderBenchmark](../../android/macrobenchmark/src/main/java/com/phonon/reader/macrobenchmark/ReaderBenchmark.kt) runs five iterations, 50 sentence taps under 100 ms each and ten vertical swipes each requiring ≥60 fps. Keep that legacy gate visible, including failures on capped devices. [ReaderBenchmarkActivity](../../android/app/src/benchmark/java/com/phonon/reader/benchmark/ReaderBenchmarkActivity.kt) discards PCM. The [published single-phone run](../../android/VERIFICATION.md#samsung-sm-s948w-benchmark-results) reports a positive p95 frame overrun despite passing average swipe cadence. Neither the isolated silent loopback tests nor this workload measures horizontal turns, present latency on API 29–30, OLED energy or audible continuity.

### Linux

Run in separate native Wayland and X11 login sessions. Confirm the selected platform and adapter in traces. Use the real embedded local backend and reject demo fallback for narration. Repeat Qt with the matching installed QPA plugin.

```sh
printf '%s\n' "$XDG_SESSION_TYPE" "$XDG_CURRENT_DESKTOP"
vulkaninfo --summary
# Wayland session
wayland-info
# X11 session
xrandr --current
glxinfo -B
reader=$(./build-linux.sh --release-bin)
"$reader"
# In a separate shell, build and run legacy Qt
qtbuild=$(mktemp -d)
cmake -S desktop -B "$qtbuild" -DCMAKE_BUILD_TYPE=RelWithDebInfo
cmake --build "$qtbuild" --parallel
QT_QPA_PLATFORM=offscreen ctest --test-dir "$qtbuild" --no-tests=error --output-on-failure
QT_QPA_PLATFORM=wayland "$qtbuild/phonon-reader"  # xcb on X11
```

For each running reader set PID to the verified process ID. Run these separately during repeated workloads, including worker PIDs in the CPU accounting.

```sh
pidstat -t -u -r -p "$PID" 1 90
perf stat -p "$PID" -e task-clock,context-switches,page-faults -- sleep 90
perf record -F 99 -g -p "$PID" -- sleep 60
perf report --stdio
cat "/proc/$PID/smaps_rollup"
grep -hE '^drm-(client-id|memory|resident|engine)' /proc/"$PID"/fdinfo/*
sensors
pw-top -b -n 60
```

Check compositor timing and GPU submissions in Sysprof or a supported vendor tool. Use WAYLAND_DEBUG=client only on a separate synthetic diagnostic run to inspect feedback when requested. For X11 use Present events if correlated, otherwise camera validation. Inspect [DRM fdinfo](https://docs.kernel.org/gpu/drm-usage-stats.html) by unique client and device to avoid counting duplicate descriptors, compare resident and allocated fields, and pair with renderer atlas counters. Use heaptrack on a separate launch, intel_gpu_top, amdgpu_top or NVIDIA Nsight Systems as supported. For energy repeat with a wall meter at fixed brightness, use RAPL where available for package-only diagnosis, and sample sensors and throttling. Inspect PipeWire ERR deltas and output-node timing, or ALSA xrun telemetry on a direct route. Missing permissions, sensors, presentation protocol, local voice or audio route are explicit gaps.

**Report one row per run.** Include raw trace location, fixture ID and decision differences, renderer and fallback events, offered intervals, p50/p95/p99/max frame and response times, numerator/denominator for jank and drops, CPU, thermal transitions, peak and retired CPU/GPU bytes, idle ticks and joules, underruns, RTF, first render and missing instrumentation. Only claim the highest path passing every applicable gate on that configuration.
