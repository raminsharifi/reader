# Phonon Reader motion integration blueprint

Phase 2 · design contract v1 · audited at `deebdf3`

[Phase 1 specification](01-motion-specification.md) governs product behavior. [Tokens](motion-tokens.v1.json), [JSON Schema](motion-tokens.v1.schema.json), [golden fixtures](motion-fixtures.v1.json) and the [Python reference](verify_motion.py) make the timing, input and leaf geometry portable. The starter code below shows the native integration seams. Product implementation and device validation belong to Phase 3.

## 1. Architecture and boundaries

Adopt a single checked-in token instance and a pure, double-precision sampler and reducer. Share the Swift implementation across Apple targets. Port the small numeric and transition core idiomatically to Kotlin and Rust, and the flat-compatible subset to C++. Keep the JSON as the source for generated constants or typed native build resources. Pin `schemaVersion` and `contract` at load or generation, reject unknown versions in CI, and ship a known-good built-in bundle. Changing v1 semantics requires a coordinated contract and fixture revision. Layout, colors and platform capability are sampled inputs. The instance holds scalar constants and curve tuples. Phase 1 and the sampler define operation ordering and equations.

A common runtime renderer would have to duplicate native text selection, PDF mapping, WebKit and accessibility, and introduce a graphics dependency across five hosts. A pure core keeps the output reproducible while permitting each host to use the safest available renderer.

| Layer | Inputs and outputs |
|---|---|
| Host intent resolver | Resolve `Step(absoluteUnit, direction)`, `Jump(exactAnchor)`, `Open/Return(bookID)` or authoritative speech progress. Resolve unit identity from the existing document index, never from TOC depth, screen count or sentence availability. |
| Pure reducer | Per-window immutable state and timestamped events in, new state plus typed effects out. Output effects include prepare/cancel proxy, request visible frame, dispatch navigation once, announce/focus, show status, and dispose resources. No access to platform UI, wall time or storage. |
| Pure sampler | Sample state and immutable environment at one timestamp. Return signed progress, transforms, clips, colors, alpha, labels and the next relevant endpoint. No mutation, callbacks or completion side effects from draw. |
| Host adapters | Main/UI-thread input arbiter, authoritative session observer and effect runner, frame driver and native painter. Async loaders return versioned immutable result data. Existing session actions retain persistence, OCR, narration and anchor ownership. |

Stage priority is open/return → manual spatial navigation → speech follow/rule → decoration. Only one stage owner at a time. Move factual controls and playback state through the model even while proxies are visible. Clear active hover/press on library scroll and hold decorative lighting and ambient effects during navigation and silent reading. Native feedback is optional and independently enabled. Trigger one selection tick after successful acknowledgment of a manual non-repeat step or a saved bookmark, with no synthetic substitute.

### Timing and numeric conventions

- Store local monotonic ticks as signed integer microseconds after subtracting a session origin in the host clock's native unit. Use nearest microsecond, ties upward for nonnegative values. A frame or worker callback crossing a thread boundary retains its identity and epoch. Keep event order for ties, including the final position sample. Invalid coordinates or a lost input sequence cancel. Clamp a frame sample clock to its last value on a backwards host stamp. Reset baselines and drop old input after suspend.
- `stampUs` means event time for input or authoritative delivery, and intended presentation time for a frame where exposed. `elapsedMs = max(0, stampUs − startUs)/1000`. For a timed path with positive multiplier `M`, use `a = sat(elapsedMs/(M·Tms))`. For physical spring equations use `t = elapsedMs/(1000·M)`. Spring velocity is per nominal second. Divide by M to express it per wall second. For spring-to-spring handoff under a changed M, convert the old wall derivative to the new nominal derivative. Direct input, velocity windows, dwell and repeat cadence, status delays and speech use unscaled wall elapsed time. Never round curve, duration, decision or progress to a device frame.
- Drain delivered events before producing a pose. In the reducer keep analytic anchors for every timed segment. During retarget or catch, sample those anchors at the event time and carry sampled positions and required derivatives. Treat a scheduler callback as a wakeup. When it fires late, sample elapsed time once and discard missed frames. Stop requests at rest and while holding a static acknowledgment pose. Schedule deadlines for loading status and repeats even when no display frame is needed.
- Commit when a reducer wake at or after the mathematical endpoint consumes the guarded dispatch once. A display prediction may draw an endpoint before its wakeup only while it is still a proxy. It cannot advance the model. Process an eligible catch timestamped before the endpoint if the dispatch has yet to be consumed. At a tie the endpoint wins. After dispatch, late input cannot unwind that commit. Record both nominal endpoint and actual presentation/dispatch times in host traces.
- Equal timestamps, equivalent event ordering, layout, renderer tier and policy must give equal logical state, dispatch targets and counts. Resample recorded traces at the same analytic timestamps to compare values at 60/90/120 Hz and variable refresh. At each refresh's own frames, compare against the analytic value at that timestamp, including skipped intervals. First on-time presentation at/after a nominal endpoint should arrive within one actual refresh interval. Track input delivery, missed frames and model acknowledgment latency separately. A delayed acknowledgment holds a destination proxy and can extend live handoff.
- Normalize coordinates to top-left, x right, y down, z toward the viewer, in logical U. Convert density and scroll sign once. Keep fractional values through the clip and transform. For a logical capture rectangle `[x0,x1]×[y0,y1]` at density `ρ`, outward-bound the raster by floor of the two scaled minima and ceil of the scaled maxima. Carry the fractional registration offset into sampling. Apply degree-to-radian conversion once before trig.

Evaluate `B(u,c1,c2) = 3(1−u)²u·c1 + 3(1−u)u²·c2 + u³`. Clamp input time, return exact endpoints and Linear directly, solve `B(u,x1,x2)=t` by bracketed bisection, then return `B(u,y1,y2)`. The reference performs 40 iterations. The contract permits absolute x residual of 0.00001.

For a spring use `λ=c/(2m)`, `ω²=k/m`, `A=x₀−g`, `B=v₀+λA`. With `d=√(ω²−λ²)`, let `F=A cos(dt)+B sin(dt)/d` and `F′=−Ad sin(dt)+B cos(dt)`. In the critical case `F=A+Bt`, `F′=B`. Return `x=g+exp(−λt)F`, `x′=exp(−λt)(F′−λF)`. Compute the first simultaneous threshold entry once per retarget and cap it at the hard end. Partition displacement and velocity into monotone spans at zeros of velocity and acceleration, respectively, find roots at both signed thresholds by bisection, and take the earliest candidate satisfying both. This avoids cadence-dependent snap or reactivation between frames. Branch on the token's damping class. Derived display clamps apply to opacity, contact, masks and progress. Sample the underlying analytical spring to carry derivatives unless a channel's policy explicitly resets them.

For release use the ordered decision table in Phase 1 §6 with inclusive tolerance `ε=10⁻⁷` for numeric thresholds, exact zero for reduced signed progress and exact unit/availability checks. Normalize projected velocity `v=clamp(−s·sign(j)·vx/(0.78W),−4,4)`. With chosen `g`, `d=|g−p₀|`, and `w=max(0,sign(g−p₀)·v)`, set `T=clamp((base+distance·d)/(1+0.24w),lo,hi)` using the path's token. Use `m=min(3,wT/(1000d))` and `p=p₀+(g−p₀)[a²(3−2a)+ma(1−a)²]`. Forced cancel, caught lift without new movement and command retargets use zero aligned speed. Finish a zero-distance segment immediately. The initial nominal derivative is `(g−p₀)m·1000/T`, with zero slope at the end. Use Travel for fresh discrete steps and Out for held-key repeats. Skip duplicate OS repeat events.

### Color and gradient contract

Decode sRGB channel values using the standard split at 0.04045, with low limb `c/12.92` and high limb `((c+0.055)/1.055)^2.4`. Convert tagged source images into the working space through color management while preserving the appearance of authored art. Multiply linear RGB by alpha, interpolate all four components, and composite with `A over B = A + B(1−A.alpha)`. Encode at the output boundary with the inverse transfer split at 0.0031308. Swatch contrast uses unpremultiplied linear relative luminance over the actual backing surface, with the usual 0.05 offset. Carry the visible palette on retarget. Select the higher-contrast endpoint foreground subject to one switch and the endpoint floor, or switch that pair atomically at 90 ms. Increased contrast is immediate. Defer ordinary palette requests to the latest one when the stage is occupied.

Generate the exact screen-space strip function from semantic roles and normalized stop positions. Roll uses linear interpolation of premultiplied values, cast shadow uses a quadratic falloff, flat shadow and crease linear. Use pixel-center normalized positions and skip zero-width bands. Use a shader or linear working target that implements the formula, or precompute a small normalized lookup strip and validate host interpolation and blending. A platform gradient's default color space is insufficient evidence. Cache strip resources and vector operations outside the frame loop. Preserve the current text or image beneath theme interpolation. A framebuffer whose compositing misses tolerance needs an explicit linear pass or a supported fallback.

## 2. Gesture ownership and state

Start with host hit testing against the untransformed live stage and resolved native mode. System gestures, assistive gestures, modal UI, links, forms, scrollbars, scrub, selection and handles, annotation, and zoom/pan have priority. Use the unclaimed inset gutter with width `clamp(0.08W,20,48)`, or eligible blank/passive hit regions from Phase 1. Pan retains ownership at zoom limits. A zoomed reader accepts explicit step commands with an in-place exchange. A tap on a sentence or a link and a secondary click keep the host behavior.

| Input | Bridge behavior |
|---|---|
| Primary mouse or click | Track a possible mouse drag from permitted blank/gutter regions. Preserve the click until the stream is claimed. Capture through exit once claimed and suppress synthetic release-click. Buttons dispatch a semantic step on native activation. Do not add an edge click recognizer. |
| Direct touch | One finger with 8 U slop. Allow passive text until long-press selection begins. Continuous section scrolling accepts a possible step only from the gutter. Second contact gives native pinch the sequence and removes the proxy immediately. |
| Stylus | Use tool type. Unclaimed tip motion in a gutter may use 4 U slop. Pencil/pen hover on library art is eligible where exposed. Barrel, eraser, active annotation, selection and palm-rejected events stay native. Pressure has no effect on progress. |
| Precise trackpad | At the reader under the pointer, require evidence of direct continuous content movement and ability to exclude inertia/wheel. Apply 6 U slop to accumulated relative displacement. Respect horizontally scrollable children. End on valid direct-end phase or 80 ms silence for a proven direct-only stream without phases. Velocity uses last direct sample, excluding timeout and momentum. A stream the host cannot classify scrolls natively. |
| Keys and assistive input | Native Previous/Next actions work with focused reader, switch and screen reader. Option+Left/Right on macOS, Command+Shift+Left/Right on iPad, Alt+Left/Right on Android, GPUI and Qt where unclaimed all mean logical Previous/Next. Maintain held state only with reliable key-up and focus lifecycle. Schedule first repeat at 360 ms and subsequent requests at 150 ms. Use 120 ms flat turns subject to queue and availability. Leave Space, text editing and vertical page commands native. Escape or first Back cancels an active preview. |

Pre-acquisition, when `max(|dx|,|dy|) ≥ slop`, acquire if `|dx| ≥ 1.5|dy|`; otherwise yield for the full stream. Observe before consuming and fail the recognizer when a native winner exists. Integrate post-slop movement once, keeping the excess from the acquisition sample. At saturation discard accumulated excess by rebasing to the clamped pose and current coordinate. On reversal through zero, clear old candidate work, preserve the committed source and use the remaining displacement toward the new absolute candidate. Retain raw positions or relative displacement for velocity, independently of saturation and slop. Merge coalesced events and collapse duplicate timestamps to the last ordered sample. For physical up append the stationary final coordinate unless an actual final movement sample supplies it. Fit the centered least-squares slope over the inclusive last 80 ms with time in seconds. Use zero when invalid, fewer than two samples, span below 12 ms, or last movement at least 64 ms ago.

The reducer captures document ID and revision, absolute unit ID, sentence or fragment, source scroll/zoom/focus, layout ID and stage origin/size, input stream ID, bound sign, renderer tier, generation and candidate ticket. `s=+1` LTR or `−1` RTL, resolved from user override → authoritative publication progression → app layout. Signed next progress is positive in either direction. Keys keep their logical meaning and visual icons, tracks and clips reflect the binding once. Freeze direction for the transaction. A true direction/layout change invalidates the old geometry.

| State/event | Reducer result |
|---|---|
| Idle / possible input | Native still owns the stream. Acquire against pristine source or let the stream pass. A fresh discrete step captures the same anchor and starts its timed segment. A missing neighbor exposes boundary state and can draw only the resisting tint. |
| Tracking | Sample `j=clamp(j₀−s·dx/(0.78W),−1,1)` with the acquired pane's frozen W. An edge samples `0.16[1−exp(−p/0.06)]` across its linear 12 U band and releases with Edge. Held input at p=1 remains a preview. |
| Tracking / valid up | Decide exactly once. Start settle or immediately dispatch an accepted in-place/reduced step. For an in-place/jump gesture show the fixed target label during tracking. Its effect runs after acknowledgment. |
| Uncommitted settle / eligible touch, mouse or tip down | Catch by sampling analytic j at down and resetting velocity. Rebase without second slop. A trackpad catches when its direct stream acquires. If a caught lift has no motion, resume prior endpoint with zero aligned speed and remaining-distance duration. Clear queued intent on catch. |
| Tracking / discrete command | Revoke the pointer stream and its candidate; start command from the authoritative anchor. Ignore its late pointer up. |
| Uncommitted settle / command | Opposite command retargets zero and drops queued steps, same direction during return retargets one, and same direction during completion retains at most one additional explicit step. Retarget with the settle cubic and zero velocity. A new opposite step requires a distinct command after rest. |
| Uncommitted / cancel | Escape, Back or ordinary capture loss returns to source. Pinch, app deactivation or native takeover clears visible overlays immediately and invalidates the stream. Cancel returns to the latest authoritative mark/anchor, with no session write, speech seek, OCR, announcement or tick. |
| Settle at endpoint one | Validate the captured source and absolute neighbor against current authoritative state. Atomically enter Pending with a one-use dispatch ticket before calling the session action. Keep the final destination pose and remove its lighting. Once dispatched, the turn is past the catch boundary. |
| Pending | Observe model result matched by dispatch ticket, document and target. Match viewport readiness independently. Show static loading after 120 ms. Success reconciles actual model anchor and announces once, then starts any retained explicit intent from the acknowledged anchor. Rejection restores authoritative content with 100 ms Blend and actionable error. A timer can reveal status only. |
| External jump/document/unit change | Revoke old visual work and stale callbacks immediately. A non-adjacent jump bypasses the queue. In-flight model commands must share the model's navigation arbitration so that a late command cannot overwrite a newer result. Stale visual results alone cannot repair a stale model write. |
| Resize, new type metrics, rotation or split geometry | Held preview cancels at its source. Resolve an already released decision once, without residual motion. Active book travel finishes at its valid requested route. Restore current text fragment/sentence plus line offset, or page-space center and zoom. Rebuild marks and fits. |
| Stronger live motion restriction | Remove decoration and proxy movement immediately. Continue held gesture logically, resolve a released decision once, preserve static status for unready open, and keep future gestures on the new policy. Re-enabling motion applies to future transitions. |

Bind callbacks to `(window, generation, docID, docRevision, unitID, layoutID, density, candidateTicket)`. Use a new ticket for a different neighbor after crossing zero. Match work to the active request and prevent out-of-order responses from restoring disposed surfaces. Keep the dispatch ticket separate from visual geometry so a resize after dispatch can await the same acknowledgment. Late OCR, annotation or EPUB assets can revise only their still-valid authoritative unit. The old raster remains frozen during a turn. On an audible identity change within the source, keep the proxy still and expose the latest authoritative mark at cancel. On an audible unit change, revoke the preview. Commit uses one existing navigation route, including its behavior for playing, buffering, paused and unplayable units.

## 3. Page geometry and safe rendering

Freeze each page's viewport raster independently at the same logical stage dimensions. Fit its own crop, rotation and page origin. Record page-to-stage transform, backing density and anchor. Flatten its paper, art/ink, verified highlights and saved annotations together, with no chrome, editing handles, focus ring, selection menu or active ink. Use pre-existing immutable data or one async bounded preparation; an unavailable neighbor is labeled neutral paper. A scanned or blank page still has an identity and can use an actual raster. A protected/unsafe source uses fixed indication and a live replacement. Never capture a window or whole chapter. Discard preview textures on every exit and release atlas/GPU entries only after the renderer stops referencing them. No preview upload or disk cache.

For `next`, top=source, base=target and `q=p`. For `previous`, top=target, base=source and `q=1−p`. Set `E=W(1−q)`, `b=sin(πq)`. Draw inside the stage. Shadow is on the base side of E. Clip the transformed top with an untransformed binding-side screen rectangle including E. Render wash/crease/roll within the visible face. Align both masks to the same mathematical edge so there is no seam. At endpoints branch exactly and draw the single corresponding surface with zero temporary lighting.

For the 3D turn use a planar homography. It is equivalent to the Phase 1 projection and avoids approximating the type and free edge with an affine mesh. Let `θ=82°q`, `D=4W`, `zmax=W sin θ`, `k=zmax/(WD)`, `c=cos θ`, `h=E(1−kW)−Wc`, `cy=H/2`. For original screen-local (x,y), the following are row-major matrices; project `[X,Y,U]=Hmat·[x,y,1]` to `[X/U,Y/U]`.

```text
LTR: [ c,       0,   h                  ]      RTL: [ c+Wk, 0, W(1−Wk−c)−h ]
     [ −cy·k,   1,   0                  ]           [ cy·k, 1, −cy·Wk       ]
     [ −k,      0,   1                  ]           [ k,    0, 1−Wk         ]
```

RTL transforms input and output coordinate basis and preserves the original UV orientation. The denominator stays above 0.75 for the entire face, and projected free edge is E in binding space. For GPU mesh rendering use just the four corners, two indexed triangles and homogeneous clip positions `(2X/W−U, U−2Y/H, 0, U)`. The hardware then perspective-interpolates the original UVs. For screen-space vertices with affine interpolation, interpolate `uv/U` and `1/U` and divide in the fragment stage. Use one UV-origin conversion at upload, clamp to edge, disable backside rendering or correct winding for its raster API, and avoid double compositing the shared diagonal. If building a tessellated affine approximation, verify texel registration against the homography across the face and near the bands before enabling the tier. Keep lighting in screen space after projection. In 2D translate the top by `−s·qW`, keep originals at full viewport size and clip by E.

Allocate at most two viewport surfaces per visible pane plus reusable lighting resources and bounded in-flight buffers. Verify both density axes and valid finite geometry before claiming input. Prefer flat on the next transaction for low power, serious thermal pressure or two presentation intervals over 1.5× nominal. Requalify after two seconds without pressure and a clean flat transaction. Critical pressure drops current proxies and retains the logical decision with reduced motion. Select tier at acquisition; texture arrival does not upgrade it. Authoritative acknowledgment and live surface swaps are distinct. A placeholder can remain in registration while its actual live page finishes, replacing via 100 ms Blend. Replacing a sharp surface already in registration is immediate.

## 4. Repository integration points

| Host | Current paths and migration seams |
|---|---|
| macOS | [macos/Package.swift](../../macos/Package.swift) uses Swift 6 and macOS 14. Add a pure `macos/Sources/ReaderMotion` package target and attach it to ReaderWorkspaceUI, ReaderLibraryUI, ReaderControlsUI and ReaderShellUI as needed. Present per-window ownership in [ReaderWindowView.swift](../../macos/Sources/ReaderShellUI/ReaderWindowView.swift) and stage geometry/overlay in [ReadingWorkspace.swift](../../macos/Sources/ReaderWorkspaceUI/ReadingWorkspace.swift). Use [PDFPageImagePipeline.swift](../../macos/Sources/ReaderWorkspaceUI/PDFPageImagePipeline.swift)'s prepared images and [PDFPageScrollView.swift](../../macos/Sources/ReaderWorkspaceUI/PDFPageScrollView.swift)'s geometry. A candidate decode/cache request needs a distinct slot and must never drive the live pipeline. Preserve [ReaderPlatformTextView.swift](../../macos/Sources/ReaderText/ReaderPlatformTextView.swift)'s native selection, ranges and anchors. Replace the directional rule clock in [WorkspaceSectionHeaderBar.swift](../../macos/Sources/ReaderWorkspaceUI/WorkspaceSectionHeaderBar.swift). Move cover timing into the shared sampler at [LibraryMotion.swift](../../macos/Sources/ReaderLibraryUI/LibraryMotion.swift) and [LibraryBookCoverView.swift](../../macos/Sources/ReaderLibraryUI/LibraryBookCoverView.swift). Route [ReaderCommandController.swift](../../macos/Sources/ReaderTransportUI/ReaderCommandController.swift) and [ReaderTransportController.swift](../../macos/Sources/ReaderTransportUI/ReaderTransportController.swift) through the same coordinator. Preserve [AppModel.swift](../../macos/Sources/ReaderState/AppModel.swift)'s `shiftSection(by:)` narration behavior. Expose a guarded absolute-target overload/result from that command path, using existing model navigation generations. Bind opening readiness to [ReaderAppSession.swift](../../macos/Sources/ReaderAppSupport/ReaderAppSession.swift), and bookmark acceptance to AppModel's bookmark queue result. |
| iPadOS | [Phonon.xcodeproj](../../ipad/Phonon.xcodeproj/project.pbxproj) has iOS 18 minimum, Swift 5 language mode and a local ReaderCore package product. Add ReaderMotion as a local package product and an explicit target dependency. Keep library source identity in [LibraryView.swift](../../ipad/App/LibraryView.swift), route overlay in [PhononApp.swift](../../ipad/App/PhononApp.swift), and pane clips and semantic commands in [ReaderView.swift](../../ipad/App/ReaderView.swift). At [PageViews.swift](../../ipad/App/PageViews.swift), remove the CATransition push on accepted page replacement. Keep the single-page crop-box PDFView, overlay provider, PKCanvasView and WKNavigationDelegate intact. A committed step calls [ReaderModel.swift](../../ipad/App/ReaderModel.swift)'s `turn` semantics, which call `move` for a section, whereas its `step` is sentence-adjacent. Expose guarded absolute-target `turn` and associate document/expected page with PDFView programmatic page changes. Use `open` and `close` readiness with the root route, with annotation/bookmark result from the store. |
| Android | [app/build.gradle.kts](../../android/app/build.gradle.kts) uses compileSdk 36 and minSdk 29; [versions](../../android/gradle/libs.versions.toml) pin Kotlin 2.1.20 and Compose BOM 2025.04.01. Add `ui/motion/MotionCore.kt` and a pane-local input/painter adapter alongside [Spatial3DMotion.kt](../../android/app/src/main/java/com/phonon/reader/ui/motion/Spatial3DMotion.kt). Replace `ReaderScreen`'s consuming horizontal drag, signed `Animatable` partial snap and early haptic with the reducer and viewport painter. Keep [ReaderScreen.kt](../../android/app/src/main/java/com/phonon/reader/ui/screens/ReaderScreen.kt)'s PDF `PdfPageCanvas` and its pinch/zoom hit regions, text selection and transport state. Use [PdfDocumentParser.kt](../../android/app/src/main/java/com/phonon/reader/data/PdfDocumentParser.kt)'s PDF raster path for safe ready images. Wire commands through [PhononReaderApp.kt](../../android/app/src/main/java/com/phonon/reader/PhononReaderApp.kt) and existing [PlaybackController.kt](../../android/app/src/main/java/com/phonon/reader/playback/PlaybackController.kt) section path, with an absolute target and state acknowledgment. Keep [ReaderViewModel.kt](../../android/app/src/main/java/com/phonon/reader/ui/ReaderViewModel.kt)'s open and bookmark store routes. Library art goes through [LibraryScreen.kt](../../android/app/src/main/java/com/phonon/reader/ui/screens/LibraryScreen.kt), with independent portal/tilt disabled when shared navigation owns the stage. [PhononShaders.kt](../../android/app/src/main/java/com/phonon/reader/ui/shaders/PhononShaders.kt) may shade the shared geometry on API 33+. |
| Linux GPUI | [Cargo.toml](../../gpui/crates/phonon-gpui/Cargo.toml) pins GPUI 0.3.0 with Wayland/X11 support. Add `gpui/crates/phonon-gpui/src/motion.rs` for pure types and sampling. In [app.rs](../../gpui/crates/phonon-gpui/src/app.rs) attach to `PhononReaderApp`'s existing frame gating, `render_center_workspace` and section action entry points. Reuse the page PNG/RenderImage route and [image_util.rs](../../gpui/crates/phonon-gpui/src/image_util.rs) decoding. Treat missing/synthesized replacement art as labeled paper until a true raster is ready. Keep `reading_scroll_handle` and text input focus. [state.rs](../../gpui/crates/phonon-gpui/src/state.rs)'s `select_section` writes position and can restart audio. Call it once on commit with captured unit after guard. Use the synchronous Result and actual unit as the model acknowledgment. [graphics.rs](../../gpui/crates/phonon-gpui/src/graphics.rs) is the natural paint bridge. Stock `Window::paint_image` is axis-aligned and `paint_surface` is Apple-only. Ship exact flat by default. The CPU inverse mapper below is a 3D oracle and an opt-in candidate only after render/atlas benchmarks. |
| Legacy Qt | [CMakeLists.txt](../../desktop/CMakeLists.txt) requires Qt 6.5 Widgets and Multimedia. Add a private `desktop/reader_motion.{h,cpp}` module, using Qt JSON resource/build generation. [main_window.cpp](../../desktop/main_window.cpp)'s `shiftSection` calls `navigate` and handles narration. Guard a captured target there. Observe current section after model acceptance and distinguish delayed worker bitmap readiness. Attach a narrow viewport event filter and sibling paint overlay to existing reader/PDF panes. Keep [reader_view.cpp](../../desktop/reader_view.cpp)'s QTextDocument, extra selections and native scrollbars intact. Use existing bookmark worker callbacks for confirmed state. Support exact 2D on the raster backend by default. QTransform can also project an immutable page when capability and performance gates pass. |

### Input, clock, accessibility and capture APIs

**macOS.** Use `NSWindow.displayLink(target:selector:)` on macOS 14, added to the main run loop in common mode. Sample `CADisplayLink.targetTimestamp` for paint and use host monotonic now for dispatch. Compare AppKit event uptime and the media clock with paired reads before choosing the event-to-frame offset. An AppKit stage bridge can use an `NSTrackingArea`, eligible mouse down/drag/up and tablet subtype filtering, and monitor the same window for capture loss. Pass right clicks, text view events and unclaimed wheel events through responders. For precision require `NSEvent.hasPreciseScrollingDeltas`, direct `phase`, and no `momentumPhase`. Calibrate content sign with the native scroll view's visual displacement and never apply device inversion a second time. Use focused command routing and AppKit key-up/repeat filtering. Apply SwiftUI `accessibilityReduceMotion` and the NSWorkspace accessibility display-options change signal. Native `NSAccessibility` announcement or focused heading update runs at committed live handoff. Use one of those routes per event. [AppKit window display link](https://developer.apple.com/documentation/appkit/nswindow) · [CADisplayLink target timestamp](https://developer.apple.com/documentation/quartzcore/cadisplaylink/targettimestamp) · [AppKit scroll deltas and phases](https://developer.apple.com/documentation/appkit/nsevent/scrollingdeltax)

**iPadOS.** Use `UIWindowScene.displayLink(target:selector:)` with `CADisplayLink`. Normalize `UITouch.timestamp` and event samples from `UIEvent.coalescedTouches(for:)` into the aligned host epoch. Ignore predicted touches for decision and velocity. A custom stage `UIGestureRecognizer` can fail before claiming horizontal intent and yield to native scroll/selection, `WKWebView.scrollView`, or PKCanvasView. Use touch types `.direct`, `.indirectPointer`, `.pencil`, mouse-button masks and `UIHoverGestureRecognizer` where supported. Honor PencilKit's current drawing policy. A separate `UIPanGestureRecognizer` with `allowedScrollTypesMask = .continuous` can probe direct trackpad support; if callbacks cannot isolate inertia or preserve PDF/WebKit ownership, keep native scrolling and use primary drag or buttons. Use `UIKeyCommand` or existing SwiftUI shortcuts and responder `pressesBegan/Ended/Cancelled` where reliable. Use `UIAccessibility.isReduceMotionEnabled`/change notification, SwiftUI live preference and `AccessibilityFocusState` or a single accessibility notification on commit. `PDFPage.draw(with:to:)`, `PDFPage.bounds(for:)`, `PDFPage.rotation` and `PDFView.convert(_:from:)` establish crop and coordinate registration. Establish a single page-space-to-raster transform, verify it against the live view, and composite saved Pencil images in that same page space. For `PDFViewPageChanged`, acknowledge only the expected document/page from `go(to:)` when programmatic, and route a real native page change as authoritative navigation. A synchronous updating flag alone cannot disambiguate a late notification. Keep WKWebView live for links and fragments. `takeSnapshot(with:completionHandler:)` is optional for an eligible visible EPUB viewport. Discard late or protected results and use a placeholder/fixed label per source availability. [Window scene display link](https://developer.apple.com/documentation/uikit/uiwindowscene/displaylink%28target%3Aselector%3A%29?changes=_3_5) · [UIKit continuous scroll selection](https://developer.apple.com/documentation/uikit/uipangesturerecognizer/allowedscrolltypesmask?changes=late_3_6) · [PDFPage API](https://developer.apple.com/documentation/pdfkit/pdfpage) · [Reduce Motion notification](https://developer.apple.com/documentation/uikit/uiaccessibility/reducemotionstatusdidchangenotification)

**Android.** Use `withFrameNanos` under one stable `LaunchedEffect` or frame owner and stop when there is no visible work. Anchor its monotonic time domain to uptime for pointer comparison, without assuming epoch equivalence in injected or test clocks. `PointerInputChange.uptimeMillis` and historical positions if exposed, or UI-thread `MotionEvent.getHistoricalX/Y/EventTime` for precise history, feed the same fit. Use `awaitEachGesture`, observe consumed changes and child eligibility before locking, and let native nested scroll, selection, zoom and system back win. Keep gesture owner across layout changes only until reducer cancellation. Filter `PointerType` / native tool type, button state, cancellation and palm semantics. A generic `ACTION_SCROLL` with `AXIS_HSCROLL` alone does not identify a direct trackpad stream. Keep it native unless the device/host adapter can prove the distinction. Use `onPreviewKeyEvent` for reader-focused semantic shortcuts and actual key-up, leaving existing editing/transport untouched. Use Compose `MotionDurationScale.scaleFactor`, `ValueAnimator.areAnimatorsEnabled()` (available at API 29) and app preference. Observe/update on the main context and lifecycle resume. Apply M once and the zero-scale restriction immediately. Use native back integration only while the preview can be canceled. Keep proxy Canvas out of semantics and publish the result through the focused control or polite live region once. `Matrix.setValues` plus a canvas bitmap draw covers geometry on API 29. Gate RuntimeShader on 33 and validate its color space, clipping and minSdk fallback. [Android Matrix](https://developer.android.com/reference/android/graphics/Matrix) · [Canvas](https://developer.android.com/reference/android/graphics/Canvas) · [MotionEvent](https://developer.android.com/reference/android/view/MotionEvent) · [ValueAnimator](https://developer.android.com/reference/android/animation/ValueAnimator) · [RuntimeShader](https://developer.android.com/reference/android/graphics/RuntimeShader)

**Linux GPUI.** Use window next-frame callbacks and a session-local `Instant`; stamp inputs on delivery where GPUI lacks their raw timestamps, preserving order. `request_animation_frame` can run on the existing window gate. Use root/element `on_mouse_*` listeners, `on_mouse_up_out` or window capture-phase listeners and the existing `FocusHandle` and action bindings. GPUI 0.3.0 has `ScrollEvent.delta`, `touch_phase` and `ScrollSource`. `Pixels` and `Pointer` together can still lack defensible direct/momentum separation on the backend; require backend verification or fall back to native wheel scrolling. Touch pan source may include synthesized momentum. Preserve keyboard action fallback on unsupported tablet/touch backends. Use `cx.reduce_motion()` plus existing env and app preference, and application deactivation to discard captured input. Attach accessible semantics to the real GPUI button/action where backend support exists. Verify AccessKit/platform delivery on Wayland and X11 before promising announcements. Use `canvas` for paint and `Window::paint_image` with transient `RenderImage` for safe immutable viewport textures.

**Legacy Qt.** A narrow event filter can observe `QMouseEvent`, `QTabletEvent`, `QTouchEvent`, `QKeyEvent::isAutoRepeat` and focus/ungrab/window-deactivate events. Use `grabMouse()/releaseMouse()` only for a claimed drag and release on all exits. `QWheelEvent::pixelDelta()`, `phase()`, device source and momentum determine eligibility; X11 pixelDelta is unreliable and Linux phase support varies. Use wheel normally if directness is unavailable. Keep native widget access through QAction/QShortcut and accessible button names. Use an accessible status or position change after commit, and a transparent, unfocusable paint-only child with no accessible semantic content. Use elapsed nanoseconds from `QElapsedTimer` for wakeups, normalize `QInputEvent::timestamp()` with a checked platform offset or use receipt time. Qt Widgets has no portable present timestamp in this stack. Run a precise timer only while visible changes need updates, let QWidget coalesce paint, and sample once per paint. Respect app policy and verified platform accessibility signals where available. [QWheelEvent](https://doc.qt.io/qt-6/qwheelevent.html) · [QElapsedTimer](https://doc.qt.io/qt-6/qelapsedtimer.html) · [QTransform](https://doc.qt.io/qt-6/qtransform.html)

## 5. Starter code

These fragments show the two shared interactions in native paint and activation layers. `LeafPose` contains the top/base surface identities, output homography or flat translation, stationary clip and lighting bands sampled by the core. `BookmarkPose` contains visible fill, scale, offset and accepted saved state. Helpers named `paintBands`, `drawRibbon` and `paint_flat_leaf` stand for the host's viewport drawing routines. Each helper consumes geometry, tokens and the semantic roles above. The effect runner belongs outside these painter snippets.

The same owner drives navigation and rendering on each host. In the following event loop `FrameWake.now` is the observed monotonic timestamp and `presentation` is the intended paint timestamp. Enqueue an acknowledgment for synchronous hosts too, so there is no reentrant mutation of an in-progress transition.

```text
handle(event):
    state, effects = reduce(state, event, authoritativeSnapshot())
    for effect in effects:
        dispatch(ticket, target):
            consume ticket before entering the session command
            session.stepIfSourceMatches(ticket.source, target, ticket)
            enqueue completion or rejection with ticket and actual anchor
        prepare(candidateKey): start bounded immutable viewport preparation
        cancel(candidateKey): revoke result token and release unused resources
        publish(result): update live focus/status and feedback once
    if event is FrameWake:
        pose = sample(state, event.presentation)
        publish paint-only pose if different
    arm at most one frame wake if a visible channel can change
    arm any separate logical deadline (such as held repeat or loading status)
```

Pointer changes can invalidate a single presentation even when a held pose has no ongoing clock. While pending, a static proxy is updated by authoritative model/resource events. Under reduced motion, publish a semantic label or live content in the same owner loop and skip pose animation entirely. Drop the old effects' resource callbacks by ticket and detach the frame source on disappearance or deactivation.

### Shared 2D micro-interaction — bookmark

Keep the actionable button and outline bounds constant. Driving the same sampled values in all hosts:

```text
press          r := Contact(current r, current r′, 1)
release/cancel r := Board(current r, current r′, 0)
iconScale      = 1 − 0.06 · sat(r)
save accepted  fill := timed(current fill → 1, Out, 120 ms)
               seat := Board(0, 0, 1); ribbonOffset = −3 U · (1 − seat)
remove accepted fill := timed(current fill → 0, In, 100 ms)
fillClip       = ribbon bounds ∩ [top, top + height · sat(fill)]
```

Use the full ribbon silhouette inside that clip for a top-down reveal and bottom-up removal. Use the translated ribbon's own coordinates for the fill mask, with the stationary icon bounds as an outer clip. Board can overshoot seating or release, while scale's contact input remains bounded. Acknowledgment immediately controls the label, shape cue and count. The animated icon is decorative and receives no input. Press is fed by the native button style/pressed callback and release/cancel by its lifecycle. Activation issues the store/editor request at most once while pending; duplicate activation returns early. A failed save keeps the old semantic state and exposes the store error. Editor opening alone never fills the bookmark or triggers feedback. Reduced motion directly uses the saved fill and static press cue.

### SwiftUI with AppKit and UIKit

Use a flipped AppKit hosting view or UIKit layer coordinates for y-down U. Use identity anchor/position for both visual layers with bounds origin zero. Keep a parent mask at the clip, so the page carries only one projective transform. `contents` receives an immutable fitted CGImage with measured crop registration and correct `contentsScale`. `CATransaction` suppresses implicit layer actions, including mask updates. Qualify Core Animation composition in a linear working space against the fixture. If the framebuffer path fails the color comparison, a bounded Metal pass using the homogeneous vertices from §3 can combine page and lighting correctly before handing off the result. [CATransform3D](https://developer.apple.com/documentation/quartzcore/catransform3d) · [Metal perspective interpolation](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf#page=176)

```swift
import QuartzCore
import SwiftUI

// h is nine row-major coefficients, in logical stage coordinates.
func applyLeaf(_ h: [CGFloat], clip: CGRect, top: CALayer, clipMask: CALayer) {
    var transform = CATransform3DIdentity
    transform.m11 = h[0]; transform.m21 = h[1]; transform.m41 = h[2]
    transform.m12 = h[3]; transform.m22 = h[4]; transform.m42 = h[5]
    transform.m14 = h[6]; transform.m24 = h[7]; transform.m44 = h[8]
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    top.transform = transform
    clipMask.frame = clip    // opaque mask belongs to top's stationary container
    CATransaction.commit()
}

// Body fragment. Sample has no side effects. The owner tracks native press state.
Button(action: owner.requestBookmarkToggle) {
    RibbonGlyph(fill: pose.fill, ribbonOffset: pose.offset)
        .scaleEffect(pose.scale)
        .accessibilityHidden(true)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
}
.accessibilityLabel(pose.saved ? "Remove bookmark" : "Add bookmark")
.disabled(owner.bookmarkWritePending)
.transaction { $0.animation = nil }
```

On macOS use the same painter inside an `NSViewRepresentable` overlay with `hitTest` returning nil, plus SwiftUI `allowsHitTesting(false)` and `accessibilityHidden(true)`. On iPad use a noninteractive `UIViewRepresentable` with inaccessible descendants and saved annotation pixels captured in PDF page coordinates. Start or resume the window/scene display link for visible changes and invalidate it on teardown. Use real `Button` activation and a `ButtonStyle` observing `configuration.isPressed` for press/release. For the actual page navigation restore the existing live `NSScrollView` or PDFView anchor at acknowledgment, and remove layers only after a registered live draw.

### Kotlin and Compose, API 29 path

Keep one Canvas inside the accurate stage bounds and draw only. Convert the forward homography to pixel coordinates by `Scale(ρ)·Hmat·Scale(1/ρ)`. Draw the base first using the immutable stage-sized bitmap and a specified destination rectangle. Apply the top clip before concatenating its matrix. Race proof the UI state with a snapshot of the reducer's render output; the frame callback consumes effects once and invalidates draw only for a changed visible pose.

```kotlin
// Called inside a Compose Canvas drawIntoCanvas block.
fun android.graphics.Canvas.paintTop(
    bitmap: android.graphics.Bitmap,
    stagePx: android.graphics.RectF,
    topClipPx: android.graphics.RectF,
    h: DoubleArray,
    density: Double,
    matrix: android.graphics.Matrix,
    values: FloatArray,
    paint: android.graphics.Paint,
) {
    values[0] = h[0].toFloat()
    values[1] = h[1].toFloat()
    values[2] = (h[2] * density).toFloat()
    values[3] = h[3].toFloat()
    values[4] = h[4].toFloat()
    values[5] = (h[5] * density).toFloat()
    values[6] = (h[6] / density).toFloat()
    values[7] = (h[7] / density).toFloat()
    values[8] = h[8].toFloat()
    matrix.setValues(values)
    val checkpoint = save()
    try {
        clipRect(topClipPx)
        concat(matrix)
        drawBitmap(bitmap, null, stagePx, paint)
    } finally {
        restoreToCount(checkpoint)
    }
}

// Composition fragment. A remembered MutableInteractionSource feeds press/cancel.
IconButton(
    enabled = !bookmarkWritePending,
    onClick = owner::requestBookmarkToggle,
    interactionSource = bookmarkInteractions,
    modifier = Modifier.semantics {
        contentDescription = if (pose.saved) "Remove bookmark" else "Add bookmark"
    },
) {
    Canvas(Modifier.size(24.dp)) {
        scale(pose.scale.toFloat()) {
            drawRibbon(pose.fill, pose.offset.dp.toPx())
        }
    }
}
```

Use `Paint.FILTER_BITMAP_FLAG`, immutable safe source bitmaps, matched logical offsets and the same light bands as Apple. `RuntimeShader` can sample analytically defined bands or linear-color strips on supported devices. API 29 can use Canvas for homography with a linear software compositing reference or separately tested gradient path. Keep graphics-only layers out of the semantics tree, and do not put a second clickable over the icon. When `InteractionSource` reports `PressInteraction.Cancel`, only retarget compression; the store is tied to the real click.

### Rust and GPUI

Use the shared homography for exact 3D conformance. This CPU inverse mapper returns original screen-local coordinates for a visible projected sample. Run it in a bounded work buffer with bilinear sampling of premultiplied linear texels, following §3 band order. Project only the prebuilt viewport texture. Gate results on both resource key and pose sequence. If benchmarking cannot sustain the budget, retain the exact flat path in the live app. The CPU path remains suitable for fixture images. A live async renderer must not feed outdated rasters into newer leaf poses.

```rust
fn inverse_leaf(h: [[f64; 3]; 3], x: f64, y: f64) -> Option<(f64, f64)> {
    // Every shared leaf homography has h[0][1] == h[2][1] == 0.
    let divisor = x * h[2][0] - h[0][0];
    if !divisor.is_finite() || divisor.abs() < 1e-12 {
        return None;
    }
    let source_x = (h[0][2] - x * h[2][2]) / divisor;
    let weight = h[2][0] * source_x + h[2][2];
    let source_y = (y * weight - h[1][0] * source_x - h[1][2]) / h[1][1];
    (source_x.is_finite() && source_y.is_finite()).then_some((source_x, source_y))
}

// Within a gpui::canvas paint closure, with stage bounds supplied by GPUI.
let _ = window.paint_image(stage, stage, Default::default(), base, 0, false);
if let Some(image) = exact_3d_frame_for_this_pose {
    let _ = window.paint_image(stage, stage, Default::default(), image, 0, false);
} else if selected_tier == Tier::Flat {
    // Shifted image bounds specify the source registration; clip stays stationary.
    paint_flat_leaf(window, top_clip, translated_stage, top, &lighting);
}
// A render failure in a frozen tier is handled by the owner before the next transaction.

// Existing focusable chrome button, with a paint-only child.
let bookmark = chrome_button("bookmark-toggle-btn", tokens, pose.saved)
    .on_click(cx.listener(|view, _, _, cx| {
        view.request_bookmark_toggle();
        cx.notify();
    }))
    .child(bookmark_canvas(pose.scale, pose.fill, pose.offset));
```

Use `window.paint_image(top_clip, translated_stage, …)` for the clipped flat plate and paint the matching screen-space bands around it. Use `paint_path` with a content mask and centered scale for the ribbon, keeping `FocusHandle`, keyboard binding, label and click behavior on the existing control. The exact GPU route would need a qualified projective surface integration beyond GPUI's public Linux image API. Handle painter return errors as capability/resource failure and defer new tier selection. Release transient `RenderImage` atlas entries with `Window::drop_image` after their last use.

### Qt Widgets compatibility

Set the overlay's `Qt::WA_TransparentForMouseEvents` and `Qt::NoFocus`. Within Qt's paint event draw base and cast shadow, then map the top bitmap using `QTransform`. In the flat production path pass a translation matrix to the same clip and painter. After restoring the painter's transform, draw crease/roll in screen space. Use explicit destination and source rectangles, including the QImage's raster dimensions and its recorded stage registration.

```cpp
QTransform toQt(const MotionHomography &h)
{
    // QTransform's constructor stores its coefficients in row-vector order.
    return QTransform(h[0][0], h[1][0], h[2][0],
                      h[0][1], h[1][1], h[2][1],
                      h[0][2], h[1][2], h[2][2]);
}

void paintTop(QPainter &painter, const LeafPose &pose, const QImage &image)
{
    painter.save();
    painter.setClipRect(pose.topClip, Qt::IntersectClip);
    painter.setRenderHint(QPainter::SmoothPixmapTransform);
    painter.setWorldTransform(toQt(pose.homography), true);
    painter.drawImage(pose.stage, image, QRectF(image.rect()));
    painter.restore();
}

// Native QAbstractButton continues to own press and action.
connect(bookmarkButton, &QAbstractButton::pressed, this, [this] {
    motion_.bookmarkPress(frameClock_.nsecsElapsed() / 1000);
});
connect(bookmarkButton, &QAbstractButton::released, this, [this] {
    motion_.bookmarkRelease(frameClock_.nsecsElapsed() / 1000);
});
connect(bookmarkButton, &QAbstractButton::clicked, this, [this] {
    requestBookmarkToggle(); // pending guard, then existing store command
});
```

In the bookmark button's paint routine draw the native button/focus style with `QStyleOptionButton`, then a center-scaled `QPainterPath` with top-down fill clip and the separate fixed outline. On store acknowledgment update the real button's accessible name and state. Arm the local clock only for a live visual segment. Cancel compression on deactivation, ungrab, or disabled state.

## 6. Other interaction wiring

| Interaction | Phase 3 implementation seam |
|---|---|
| Library | Use same Board, Aim and Contact channels and width classes from Phase 1 §3. Register raw pointer coordinates to the original cover. Keep row, keyboard focus, selection outline and native hit area stable. Preserve selection mode and hover delay, cancel when scroll or context menu wins. Treat a single raster cover as registered art with lighting only. |
| Open and return | Resolve open on native activation, hold source pose without re-triggering press, reserve reader layout and capture destination geometry. Separate model/data, route and proxy readiness. Use one book-flight q and Phase 1 §4 windows. Compute `q = sat(q₀ + elapsed/(440M))` opening or `sat(q₀ − elapsed/(340M))` returning, preserving current q on reversal. An in-place exchange operates on the visible Blend opacity using proportional remaining time. Preserve library scroll/focus by stable book ID. Different book, failed readiness, under 75% source visibility or unsafe geometry use the prescribed in-place/failure route. Maintain one real accessible route, switch at successful handoff and keep model close/save ownership. |
| Sentence and follow | Subscribe to actual audible identity and playback run. Use host's existing exact ranges and PDF mappings, and start new fragments at 35%, 90 ms Out; previous marks fade 70 ms In. On an event inside that rise, clear old layers and show the latest mark at full strength. Keep native selection above. Keep follow inside the 20–80% band or target the first line at 32% H, with 180 ms Travel for ≤0.8H and instant farther reposition. Manual interaction interrupts and imposes the 2 s quiet period. Apply to the existing AppKit text scroll/selection view, iPad reflow ScrollView or verified PDF overlays, Compose list/PDF Canvas, GPUI scroll handle and Qt viewport selection. Use the 240 ms linear header rule for eligible automatic steps or section jumps only. |
| Scrub | Use a navigable-unit track distinct from sentence transport. Reverse the two thumb centers for RTL, use `floor(r(N−1)+0.5)`, and commit a single explicit jump even to an adjacent unit. Thumb size, label, preview thumbnail delay and snap use the tokens. Cancel resolves current authoritative position and invalidates thumbnails. Keep keyboard visual arrows, logical accessibility increment/decrement and exact jumps; a release on the current unit preserves sentence and offset. |
| Theme and policy | Use existing semantic theme resolvers, with a single glyph layer. Palette requests during a spatial transaction collapse to the latest choice. Contrast/reduced changes take priority. Reduced motion stops proxy motion, uses fixed tracking labels and immediate approved actions, and keeps native feedback preference independent. Existing launch animation, backend, OCR policy and reading formats require no migration. |

## 7. Validation and acceptance

Run from repository root:

```sh
python3 docs/motion/verify_motion.py
```

The dependency-free verifier checks token schema shape, core semantic constraints, scalar fixtures and endpoint equivalence at 60/90/120 Hz with 0.5×, 1× and 2× timing. Golden expected values are committed separately from the implementation and the verifier never rewrites them. Numeric reference fixtures cover release and curve shape, velocity, spring samples, homography and RTL, complementary composition, premultiplied linear interpolation and scrub. `hostScenarios` in the same JSON describe assertions for scan/OCR, EPUB rotation, live Reduce Motion and external navigation races. They require actual host adapters and are deliberately excluded from the Python pass count.

| Phase 1 trace | Verified scalar result |
|---|---|
| Stationary LTR, −187.2 U at W=1000 U | j=+0.24, complete, 269.6 ms, half p=0.62. −187.122 U cancels. |
| RTL flick, +62.4 U and +1560 U/s at W=1000 U | j=+0.08, v=2, complete, 204.864865 ms and half p=0.591216. A 0.049 flick at 4/s cancels. |
| Opposing release | p=0.42, v=−1 cancels in 115.322581 ms with half p=0.195585. p=0.30, v=−0.70 fails projection. |
| Catch next at j=+0.60 | 624 U right yields j=−0.20; 702 U yields j=−0.30. On stationary release the first cancels and the second picks Previous. Host success must dispatch once. |
| Half-turn projection and inversion | E=500 U, θ=41°, D=4000 U, h=−336.716959 U, zMax=656.059029 U, midpoint x=44.268146 U. At q=0.25 RTL edge x=250 U. Complementary turn produces the same top/base/q. |
| RTL scrub | r=0.375, index 2, label 3 of 5. Host cancellation must retain the actual sentence and offset. |

For Phase 3, replay relative microsecond timestamps through injected event/frame clocks. Log post-reducer state, consumed effects, source and destination IDs, authority results, focus and announcements. Compare logical dispatch targets/counts exactly, normalized values within 0.001, geometry within 0.5 U, angles within 0.1°, opacity within 0.01 and endpoint presentation within a refresh interval with no misses. Add delayed frames, duplicate frame ticks, late input and changed refresh cadence. Positional decisions and actual render timestamps must use the same replay source. Distinguish dispatch, model acknowledgment and registered live-surface display.

For render goldens, use synthetic viewport plates A/B with labeled asymmetric corners, page margins, crop offsets, alternating registration lines and a faux annotation under each band. Use W=1000 and H=800 plus a differently sized stage and a fractional density. Capture exact q=0, 0.25, 0.5, 0.75 and 1 in both progress directions, both bindings and both tiers. Compare before text rasterization differences, use known in-band sample positions and supplement captures with a linear RGBA dump. Record attachment's contract version, backend, tier, display density, palette and source-key/anchor provenance. Check free-edge registration under fractional clips, shadow extent/curve, exact endpoint layer removal, no flipped letters and no diagonal seam. Preserve a separate live-document test for native font, focus, artwork color management and annotations.

Run Phase 1's remaining interaction matrix on hosts: first/last and one-unit boundaries, reverse speed, long holds, cancel after 90%, key repeats and opposite keys, capture loss, text selection, Pencil/pen ink, pinch and pan-to-edge, continuous scroll, WKWebView links/fragments, missing cover and failed load, resize/split, late resource delivery, performance fallback and silent-rest audio. Verify stable zoom/scroll, single native route, no residual overlays, no duplicate model writes or feedback, and zero motion-driven frame work at rest.

## 8. Phase 1 ambiguities and Phase 3 decisions

| Open question | Working interpretation and verification |
|---|---|
| Spring threshold crossed between frames; catch asks for the exact presented pose | Use continuous first threshold entry and analytic sampling at event timestamp. A compositor's last delivered frame can lag under pressure. Compare first post-catch pose to the last presentation on devices and decide if Phase 1 needs explicit last-presented semantics for a catch during a missed frame. |
| Velocity at phased trackpad end versus a timeout | Keep timestamp of last direct sample. For a phase-end with a real final movement preserve it; for a stationary phase-end use its position and timestamp if the stream supports both. Never append a fake sample 80 ms after the last direct delta for timeout. Verify backend sign and direct/momentum classification separately. |
| Threshold tolerance and zero | Apply epsilon to release inequalities, with exact p=0 and exact sign for candidate identity. A tiny residual around zero may request a candidate. If preview thrash warrants a deadband, decide its size and whether it affects decisions before changing v1 fixtures. |
| Catch eligibility outside the original gutter | Recheck native priority and active mode on all catches. Interpret eligible as the same admissible start regions as a fresh gesture, except slop is waived for a caught pointer. Confirm touch/pinch handoff for native PDFKit and Android when a second contact occurs after claim. |
| Boundary tint edge and foil radial shape | Use the attempted physical pull edge for tint (next uses the free edge, previous the binding edge), and a linear radial envelope for foil. Phase 1 gives a falloff radius without a radial exponent, and calls out the attempted edge without a binding map. Confirm both in visual review. |
| Mid-flight open reversal and changing a return jacket | Preserve captured pose on a reversal so q remains continuous. A fresh return targets a flat jacket. If only a different measured jacket or a different valid rectangle is available mid-flight, decide whether to hold frozen geometry until completion or enter the in-place route at once. |
| Superseding pending intent and endpoint clock tie | Preserve one latest explicit pending intent, absolute jumps outrank steps, and endpoint wins exact ties. Verify holds across input loss, delayed callbacks and app foreground transitions. Clarify whether a release accepted during a late input sample just before a consumed commit should prioritize screen presentation over timestamp. |
| Motion-duration scale and already-running segments | Snapshot positive M at segment start and retarget analytically if it changes while visible. Apply zero/reduced changes immediately. Phase 1 does not specify whether positive scale updates change an existing segment or future segments only. Explicitly exercise scale transitions in Phase 3. |
| Native model acknowledgment versus actual presentation | Proposed contract treats the model decision and visual readiness separately, with one announcement at live registration/accepted route. Confirm whether loading placeholders warrant announcing their known target immediately or waiting for first real content. Distinguish model rejection from a renderer failure after valid navigation. |
| Default 3D on Linux and host capabilities | Phase 1 specifies a safe 2D fallback. GPUI public Linux paint APIs lack a projective image primitive. Qualify a projective path, native accessibility, hardware feedback, precision trackpad classification and resource budgets platform by platform. Until qualified, use the stated flat or semantic fallback and compare only equivalent tiers. |
| Renderer color management and late resource quality | Test all working-space and compositing paths against gradient goldens. Define the acceptance criterion for actual page rasters lower than live resolution but valid as temporary preview. Keep page identity and authored color stable and treat a labeled placeholder as an explicit separate state. |
| Narration handoff on pause and scans | A canceled preview retains source fragment and paused state. An accepted step delegates existing narration behavior, which differs between hosts. Confirm requirement for paused state after a successful navigation if a host's normal action changes it. Validate empty PDF pages against each model's page-to-section mapping and candidate identity. |
