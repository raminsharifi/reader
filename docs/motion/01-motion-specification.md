# Phonon Reader motion specification

Phase 1 · design contract v1 · input to Phase 2 · baseline `deebdf3`

**A firm board, a light leaf, still ink.** A jacket lifts toward the hand and comes down with one soft rebound. A leaf follows the hand exactly and settles without bouncing. Once reading starts, the only moving mark should be the one that helps the eye find its place.

This document defines target behavior for macOS, iPadOS, Android, Linux GPUI and legacy Qt. It covers the library through return from reading. It does not change the launch sequence, introduce pagination, require a new rendering engine or change speech, OCR or persistence policy. Values below are normative design choices. The source observations in §1 describe the starting point.

## 1. Existing behavior to reconcile

Paths are relative to the repository root.

| Surface | Evidence | Phase 2 consequence |
|---|---|---|
| macOS SwiftUI / AppKit | `macos/Sources/ReaderLibraryUI/LibraryMotion.swift` lifts only the jacket by 1.5, 2.5 or 4 pt. `ReaderWorkspaceUI/WorkspaceSectionHeaderBar.swift` runs a 400 ms directional rule. `ReaderText/ReaderPlatformTextView.swift` owns selection, exact ranges and scroll anchors. | Keep the three lifts and stationary hit regions. Replace the independent header clock. Keep the live text view and PDF scroll view intact beneath transient art. |
| iPadOS SwiftUI / PDFKit | `ipad/App/LibraryView.swift` uses shelf entrance and scroll rotation. `PageViews.swift` uses a 230 ms push on a single crop-box PDF page, annotation overlays, range highlights and a separate WKWebView for EPUB. | Remove competing push and shelf rotations on these paths. Only a committed change may feed PDF page callbacks. Preserve Pencil input, web links and fragments. |
| Android Compose / Canvas / AGSL | Under `android/app/src/main/java/com/phonon/reader/ui/`, `screens/ReaderScreen.kt` uses 0.78 width travel and zoom gating. `motion/Spatial3DMotion.kt` has a signed dual leaf, 82° cap, 0.24 distance and mixed pixel/width velocity cutoffs, portal and tilt. | Keep the travel, cap and two leaf roles. Replace the raw 880 px/s alternative and partial end snaps. Map signs once. Shaders may shade the shared geometry only. |
| Linux Rust GPUI | `gpui/crates/phonon-gpui/src/app.rs` gates active frames, handles section actions and scrolls to speech. `state.rs` writes progress and can restart narration at section selection. | Preview from immutable data. Never call selection to obtain a preview. Request frames only while a visible value changes. |
| Legacy Qt | `desktop/main_window.cpp` separates section stepping from general navigation. `desktop/reader_view.cpp` highlights with extra selections and adjusts the scrollbar. | Keep the document, selection and scrollbars in place. A clipped temporary paint layer can provide the same flat turn without a GPU. |

## 2. Shared measurement and timing

- Use logical units **U** (Apple points, Android dp, GPUI logical pixels, Qt device-independent pixels). Convert event positions, deltas, dimensions and velocities to the same space once. Round only final raster bounds outward to device pixels. Use monotonic timestamps, seconds for equations and milliseconds for durations. A frame count never determines a transition's duration.
- The reading stage is the unobscured content rectangle after safe areas, persistent controls, bars and dividers. Let its size be `W × H`. A split gesture uses the width of the pane where it began. Freeze it until release. Each pane renders with its own dimensions. Invalid or zero geometry disables spatial motion.
- Origin is top left, x right, y down, z toward the viewer. Projection of local `(x,y,z)` about camera center `C` is `C + ((x,y) − C) D/(D − z)`. Distances are in U. Angle tables use degrees, trig functions take radians. All clips are in the final viewport. Never mirror text, art, annotation coordinates or page texture UVs.
- `sat(x) = min(1,max(0,x))`, `mix(a,b,t) = a + (b−a)t`, `window(t,a,b) = sat((t−a)/(b−a))`. Evaluate easings on clamped time. For a cubic Bézier with endpoints (0,0) and (1,1), solve x for time then read y, absolute x error ≤ 0.00001. Unless specified, interpolate with **Out**. Composite opacity and colors in premultiplied linear sRGB.
- Sample all channels from the same timestamp. On retarget, evaluate the presentation first. Transfer position and velocity between springs. Timed color/opacity changes start from the displayed value. Never stack native defaults, implicit layout animations or delayed callbacks on these channels.

| Curve | Cubic Bézier (x1, y1, x2, y2) | Use |
|---|---|---|
| Linear | (0, 0, 1, 1) | finger, progress, header clock |
| Out | (0.20, 0, 0, 1) | acquire attention, settle small changes |
| In | (0.40, 0, 1, 1) | removal |
| Travel | (0.32, 0, 0.16, 1) | book flight and deliberate key turns |
| Blend | (0.40, 0, 0.60, 1) | color and opacity exchange |

### Springs

Normalize a channel to its full excursion. For a constant target `g`, solve `m x″ + c x′ + k(x−g) = 0` with unit mass, times in seconds, `ω = √(k/m)`, `ζ = c/(2mω)`. Use the analytic response below wherever native solvers differ. Define `a=x₀−g`, `b=v₀+ζωa` and `d=ω√(1−ζ²)`.

- For ζ < 1, `x = g + exp(−ζωt) [a cos(dt) + b sin(dt)/d]`.
- For ζ = 1, `x = g + exp(−ωt) (a + bt)`.

| Token | m | k (s⁻²) | c (s⁻¹) | ζ | Hard end from last target change | Channels |
|---|---:|---:|---:|---:|---:|---|
| Board | 1 | 576 | 36 | 0.75 | 400 ms | jacket lift, scale recovery, bookmark seating |
| Aim | 1 | 1600 | 80 | 1 | 240 ms | hover coordinates, foil, shadow tracking |
| Contact | 1 | 3600 | 120 | 1 | 160 ms | compression, scrub thumb |
| Edge | 1 | 900 | 60 | 1 | 320 ms | return from unavailable edge |

Start at rest unless retargeted. Snap to exact target and zero velocity at the hard end or when both `abs(x−g) ≤ 0.001` and `abs(x′) ≤ 0.01/s`, whichever comes first. Board overshoots a unit step by about 2.84%. Bound opacity, masks, contact and progress to [0,1]. Never apply Board to text, a camera or a turn. Drag is direct. Release uses §6.

### Material and attention

Use the active theme's semantic roles. Warm Editorial references from `macos/Sources/ReaderDesign/ReaderColorPalette.swift` and GPUI `theme.rs` are paper `#FAF6F0`, board `#E8D8C8`, ink `#282321`, action `#785040`, copper `#C17C60`, reflow highlight `#F2DFD4`. Paper and ink supply lighting, action supplies persistent marks and copper supplies transient glints. Keep authored PDF and EPUB artwork unchanged. Use theme contrast variants and a shape cue in addition to color.

Give one large movement the stage. Book travel excludes turns. A turn excludes auto-scroll, decorative header motion and theme travel. Hold decorative foil, ambient drift, cover sweeps and idle transport ornament still during navigation and silent reading. Keep factual progress, playback state and accessible controls live. No motion-generated sound. Where enabled and supported, issue one light native selection tick at successful manual turn or bookmark commit, never on preview, repeat, auto-advance, failure or cancel. No synthetic substitute is required.

## 3. Library interaction

Only the cover moves. Row, title, metadata, selection outline, focus ring and hit area remain fixed. Keep the original layout slot throughout. Width classes refer to the displayed jacket before transforms.

| Jacket width | Lift L | Max yaw | Max pitch | Art travel A | Hover scale |
|---|---:|---:|---:|---:|---:|
| < 40 U | 1.5 U | 3° | 2° | 0.5 U | 1.012 |
| 40 to < 80 U | 2.5 U | 5° | 3° | 1 U | 1.018 |
| ≥ 80 U | 4 U | 7° | 4° | 2 U | 1.025 |

1. At entry, resolve pointer in the original jacket bounds to `u,v = clamp(2·fraction−1,−1,1)` per axis. Hover over the rest of a row and keyboard focus use (0,0). Aim follows these coordinates. No gyroscope input, perpetual rocking, scroll-linked yaw or list stagger. After 40 ms uninterrupted hover or immediately on focus, set Board engagement `e=1`. On exit with no focus, target zero for e and Aim. Scrolling cancels hover and press, reacquiring hover after 80 ms stationary.
2. On primary down, target Contact `r=1` immediately, sample the contact point, and set e's target to 1. Touch has no pre-hover. Release or cancel targets r to zero using Board, bounded to [0,1]. Resolve e from hover or focus again. A drag owned by scrolling, context menu or selection never activates a book.
3. Use `f=e(1−0.70r)`. Scale around center by `1+(hoverScale−1)f−0.028r`. Translate internal artwork by `(−u,−v) A f` within its mask, with A of overscan on each side. For a single flat cover image leave art fixed and move only the light. Spine and printed labels stay registered. Foil glint center is `(0.5+0.28u,0.5+0.24v)` of the face, radial falloff to zero at 0.35 jacket widths, peak paper alpha `0.14f`.
4. Pitch by `v·maxPitch·f`, then yaw by `u·maxYaw·f` about center using `(y,z) → (y cos α−z sin α, y sin α+z cos α)` then `(x,z) → (x cos β+z sin β, −x sin β+z cos β)`. Project with D = 5 × longer jacket side, C at center. Translate up by `Lf`. Ink shadow offset `(−uAf, 1+Lf)`, Gaussian σ `1+0.75Lf` U, alpha `0.12+0.08f`. Clip overflow at viewport, never the row.
5. Selection persists flat after disengagement. Fade in a 2 U inset action outline and check over 100 ms Out, remove over 80 ms In. Native focus is immediate and separate. Preserve the surface's activation semantics. In selection mode activation toggles selection only. A normal open takes the current pose immediately, with no second press or selection delay. Enter or accessibility Open uses the same route.

## 4. Opening and returning a book

Use one transient jacket and one paper plane above the library, below system UI. Capture the visible source by stable book ID and its current pose, the library scroll anchor and focus. Destination B is the final reading stage, excluding transport and sidebars. Source A is the untransformed jacket rectangle in the same window. Reserve both layouts. Suppress the duplicate jacket only while its proxy is present. Never animate the live text layout or resize a PDF renderer on every frame.

**Readiness.** Begin the open request on activation. Hold the lifted source when available while obtaining identity, resume location and destination bounds. After 120 ms show a static opening status beside the title. When ready, start travel using a stable page preview or paper with the real title and section/page label. Do not wait for OCR, voice, web resources or full resolution. On source absence, < 75% visible area, different windows, invalid bounds or missing safe proxy, exchange surfaces in place over 140 ms Blend. File-open and deep links use this path. If no jacket exists, never synthesize a flight from the screen center.

Let `q` advance linearly 0 → 1 over **440 ms** for open and 1 → 0 over **340 ms** for return. Reuse the same functions in reverse. For return, restore the library's stored scroll position first and remeasure the same ID. If filtered out, removed or offscreen use the in-place exchange and restore focus to the nearest surviving row or the library heading. Never scroll the shelf to manufacture a destination.

| Channel | Exact sample at q |
|---|---|
| Initial pose | Multiply the captured jacket's deviations from flat by `1−Out(window(q,0,0.22))`. Return uses a flat target pose. Restore focus engagement after landing. |
| Paper frame | `t=Travel(window(q,0.04,0.90))`. Interpolate center, width and height A → B with t, adding `−min(24 U,0.04H) sin(πt)` to center y. Radius transitions from the measured cover radius to the stage radius with t. |
| Binding | Left for LTR, right for RTL. Jacket shares the paper frame. Aspect-fit the original face inside it, pin to binding and center vertically, fill excess with board. Project around the midpoint of the binding, D = 4 × longer current frame side. A point at distance x from binding maps to `(x cos θ, y, x sin θ)` in binding-local coordinates before projection. |
| Cover swing | `θ=82°·Travel(window(q,0.16,0.76))`. Jacket alpha `1−Blend(window(q,0.52,0.76))`. Clip to the moving frame. Ink binding shadow peaks at `0.22 sin(π·window(q,0.16,0.76))`, fading linearly across 6% of frame width. |
| Surround | Ink scrim over library `0.28 sin(πq)`. Reader background and fixed chrome fade in with `Blend(window(q,0.56,0.90))`, behind the plane. |
| Content | Paper is opaque. Reveal the final-size destination preview inside the frame mask at its final coordinates with `Blend(window(q,0.68,1))`. Reveal the live surface at q=1 with identical registration. If only a placeholder was ready, replace it in place over 100 ms Blend when ready. |

Back while opening cancels the pending request or runs q back to 0 in `340q` ms. Reopen the same book during return by continuing from q over `440(1−q)` ms. In-place exchanges reverse from current opacity with proportional remaining time. A different open invalidates the old request and uses the in-place route. On error restore the last valid surface, focus and status, without a success tick. Keep one accessible route active, switch focus to the resumed heading or reading anchor once on success, and release proxies on all exits. Existing document close/save policy belongs to the session, never to a proxy's disappearance.

## 5. What turns

A **step** means the next or previous navigable unit in document order. A **jump** has an explicit target such as a bookmark, search result, fragment, scrub release or table of contents item. Resolve intent before selecting an effect. A section index is never a screen count.

| Content or intent | Unit and landing | Full motion |
|---|---|---|
| Visual PDF at fit, including a scan | One actual page, including pages with zero sentences. Land on the requested page using its own crop, rotation and fit. | 3D leaf by default for a manual step |
| PDF reflow only | One page-backed section. Use its first chunk or the scanned-page status if empty. | 2D leaf |
| Split PDF or split EPUB | One shared step. Keep divider and both scroll containers stationary. | Two synchronized 2D leaves using the same p, one clip per pane |
| EPUB reflow, chapter reader or scrolling web spine item | One spine section per explicit section step. Land at the section start in either direction. Preserve fragment or sentence for a jump. | 2D leaf for a step. Native vertical scroll within the section |
| Continuous reading across sections | Scrolling through a heading changes the location naturally. Explicit next/previous section targets the next/previous section start. | No leaf on scroll. For explicit navigation use the jump rule |
| True fixed pages or stable pagination, if supplied by a host | One existing page per page action. Chapter actions remain section navigation. Discard layout-derived page identity on reflow. | 3D for adjacent page steps. No invented sheets for long sections |
| Zoomed or horizontally pannable content | Pan owns the surface, including at pan limits. Buttons and keys still step using the host's zoom and anchor policy. | In-place exchange, 120 ms Blend |
| Jump, including adjacent scrub target | Exact requested anchor. No intermediate sections visited. | Same scroll surface within 0.8H of target offset uses 180 ms Travel. Otherwise exchange in place over 120 ms Blend |
| Speech advance, including across a section | Actual playback position according to the model. | No turn or simulated gesture. Use §8 |

For a step that uses a jump or in-place effect, keep the current surface still during tracking and show the fixed target label from §9. Apply the same release decision, then dispatch immediately on acceptance and run the prescribed effect on acknowledgment. Skip timed leaf settle and its catch window on that path.

A flat preference caps 3D at 2D. A missing safe perspective transform uses 2D. A missing second surface uses a neutral paper preview with the known section title or page number. If even the current surface cannot be represented safely, use a fixed progress indication during drag and the in-place exchange on success. Reduced motion overrides all rows. Never switch rendering tiers halfway through a drag for a late-arriving texture.

**Reading direction.** Let `s=+1` for left binding (LTR) and `s=−1` for right binding (RTL). Resolve explicit user progression override, then authoritative publication progression, then the app's layout direction. Freeze s during the transaction. Mixed-language paragraphs do not reverse the book. Next always advances the logical index. With LTR, drag left for next and right for previous. RTL reverses those gestures, the binding, directional icons, header and scrub rail. Explicitly named commands retain their meaning. Vertical writing without horizontal progression metadata keeps native text flow and uses the resolved binding for explicit steps.

## 6. One input and navigation contract

### Gesture ownership

Honor system-reserved edges, modal controls, assistive gestures, active ink, native selection and handles, links, form fields, scrollbars, scrubbing, pinch and zoom/pan first. Then consider the following inputs. Use a gutter of `clamp(0.08W,20 U,48 U)` just inside each available edge, excluding system insets. A gutter never covers an interactive target. A tap on a sentence retains its existing action. Always provide labeled Previous and Next controls.

| Device | Acquire | Release or alternative |
|---|---|---|
| Mouse | Primary drag from an unoccupied gutter or blank paper margin. Slop 4 U. Capture through pointer exit. Text drag selects. Secondary click retains context menu. | Primary up settles. Click a navigation control for a discrete step. Wheel scrolls normally. |
| Precision trackpad | Integrate direct horizontal **content** displacement after OS scroll-direction mapping, slop 6 U. Use the reader under the pointer unless a child scrolls horizontally. | End on direct phase end, discard momentum. Without phases end after 80 ms silence, using last direct sample time for velocity. Only accept streams distinguishable from wheel ticks and inertia. Otherwise use click-drag or controls. |
| Touch | One finger, slop 8 U. Start on blank paper or gutter, or on passive text before long-press selection wins. In continuous mode only the gutter starts a section gesture. | Lift settles. A second contact cancels into native pinch. No edge-tap interception. |
| Stylus | Hover tracks the jacket like a mouse. Tip drag in a gutter, slop 4 U, only outside annotation and selection modes. Ignore pressure for travel. | Tip up settles. Barrel, eraser, Pencil drawing and palm-rejected events never turn. |
| Keyboard, switch, screen reader, navigation buttons | Invoke semantic Previous/Next on the focused reader. Existing section bindings are Option+Left/Right on macOS, Command+Shift+Left/Right on iPad, Alt+Left/Right on GPUI and Qt. Use Alt+Left/Right on Android where available and unclaimed. Each pair means Previous/Next respectively, including RTL. | Use discrete timing below. Expose named accessibility actions. Keep Space for transport where bound, native text keys for editing and vertical paging for scroll. Escape or the first Back cancels an active preview. |

Wait until `max(abs(dx),abs(dy)) ≥ slop`. Acquire only if `abs(dx) ≥ 1.5 abs(dy)` at that sample. Otherwise yield the entire sequence. Never steal an established vertical scroll or a child interaction. Subtract horizontal slop once in the initial direction, keeping excess travel. Subsequent displacement is signed, with no repeated dead zone. Disable synthetic click after acquisition. A gesture that never acquires has no navigation effect.

### Progress and decision

Let `L=0.78W`. Signed progress `j=clamp(j₀−s·dx/L,−1,1)` uses displacement after slop and `j₀=0` at rest. Next has positive j, previous negative. Use `p=abs(j)` and `n=sign(j)`. Render directly on each input sample. For a missing or invalid pointer position, cancel. At saturation rebase the origin to discard excess travel so the next reverse delta takes effect immediately. Crossing zero swaps the neighbor exactly at the unchanged source pose. Rest at zero has no neighbor.

Estimate physical horizontal velocity from timestamped positions, including coalesced samples. Use the least-squares slope `Σ((t−mean(t))(x−mean(x))) / Σ((t−mean(t))²)` over the last 80 ms ending at release, with seconds as units. Include a stationary final sample on lift. Combine duplicate timestamps using the latest position. Fewer than two samples, span < 12 ms, no movement for ≥ 64 ms or invalid velocity gives zero. For a relative device use accumulated content displacement. Define `v=clamp(−s·n·vx/L,−4,4)` in progress/s, positive toward the preview. No device-pixel speed threshold.

Apply the **first matching row** on release. Equality is intentional.

| Priority | Condition | Destination progress g |
|---|---|---|
| 1 | Cancel, invalid source, p = 0 or unavailable neighbor | 0 |
| 2 | v ≤ −0.85 | 0, even beyond halfway |
| 3 | p ≥ 0.05 and v ≥ 1.20 | 1 |
| 4 | p ≥ 0.24 and `p + 0.10v ≥ 0.24` | 1 |
| 5 | Otherwise | 0 |

Use double precision for the decision and compare within 0.0000001 of a threshold as equal. For a missing neighbor keep content still. Apply a resisting edge tint in a 12 U band at the attempted edge, action alpha `0.16·(1−exp(−p/0.06))` at the edge falling linearly inward. Return its normalized intensity to zero with Edge on release. No placeholder, wraparound or haptic. Disable unavailable commands and expose boundary state.

### Release and discrete timing

For a released drag, let `d=abs(g−p₀)` and `w=max(0,sign(g−p₀)·v)`. At d = 0 finish immediately. Otherwise use the following durations in ms, with no rounding until presentation.

| Path | Duration T |
|---|---|
| 3D completion | `clamp((110+210d)/(1+0.24w),90,320)` |
| 2D completion | `clamp((90+160d)/(1+0.24w),80,250)` |
| Cancellation, either leaf | `clamp((80+150d)/(1+0.24w),70,230)` |
| Fresh button, key or assistive step | 320 ms 3D or 250 ms 2D, Travel from 0 to 1 |
| Held key repeat | First repeat after 360 ms, then 150 ms per step. Use 120 ms 2D Out for repeats. Stop on key-up or boundary. |

For drag settle use `a=sat(elapsed_ms/T)`, `m=min(3,w·T/(1000d))` and `p=mix(p₀,g,3a²−2a³+m·a(1−a)²)`. This cubic starts with the bounded aligned release velocity, finishes with zero velocity and never overshoots. Opposing momentum is braked at the decision. Forced cancel uses w=0. Ignore duplicate OS auto-repeat when generating the held cadence. Devices without a reliable held signal use discrete actions.

### Transactions, interruption and failure

Keep a source anchor (document ID, revision, unit, sentence or fragment, scroll/zoom and focus), absolute candidate, direction, presentation p and generation. A candidate names a real unit in the captured document. The preview has no independent navigation authority. Use one owner per reader window.

| State / event | Required transition |
|---|---|
| Idle → acquired or command | Capture the source and candidate. Prepare at most one neighbor without mutating the session. Enter tracking or timed settle. |
| Tracking → release | Resolve once with the table. Settle toward 0 or 1. Reaching 1 under a held finger alone never commits. |
| Settling in either direction → eligible down | **Catch** at the exact presented j, including a key-driven turn. Freeze the clock immediately, clear old velocity and rebase displacement to this point. No second slop after a catch. Direct trackpad input catches on acquisition. A lift with no movement resumes the prior destination from this pose with w=0. |
| Tracking through zero | Invalidate the old preview, preserve the source and take the other side's remaining displacement immediately. A release can commit at most one neighbor. |
| Opposite command before commit | Cancel to 0 from the current pose. A second distinct command after rest can step the other way. Same-direction command while returning retargets 1. Use the drag settle curve with w=0 for command retargets. While completing, keep at most one additional requested step, started after acknowledgment. A catch or cancel clears it. |
| Escape, Back, capture loss, second contact, app inactive | Cancel tracking or uncommitted settle. For pinch, backgrounding and native takeover remove the overlay immediately. Re-enable live interaction and discard stale events. |
| Settle reaches 0 | Remove preview and restore live source without writing position, seeking audio, announcing a page or firing OCR. |
| Settle reaches 1 | Validate generation, document, source unit and neighbor. Dispatch the existing navigation action **once** for the captured target. This is the commit boundary. The transaction is no longer catchable. Hold a stationary destination until the model confirms it. |
| Pending acknowledgment | Keep controls responsive. Serialize requests, retaining only the last explicit intent. Never redispatch on redraw. On success reconcile to actual model position, swap in live content, announce once and clear the overlay. On rejection restore the authoritative view with 100 ms Blend and expose the error. |
| New document, jump, stale revision or external position change | Revoke incompatible previews and pending callbacks. A newer authoritative navigation wins. Never restore an obsolete source over it. After commit a reverse action is a fresh transaction. |

During tracking the gesture owns direction. A discrete navigation command supersedes tracking by discarding its pointer stream and applying the command to the committed anchor. A non-adjacent jump always bypasses the step queue. No preview writes bookmarks, changes the queue, stops speech, starts OCR or makes a second accessible copy of text. After 120 ms pending show static loading status. On load failure retain the last valid content and an actionable error. Completion timers cannot manufacture acknowledgment.

## 7. Leaf renderer

Use the same composition for both directions. In binding-local coordinates x runs from spine (0) to free edge (W). Convert final geometry to screen x as x for LTR and W−x for RTL, sampling the original page in corresponding screen coordinates. For **next**, top is source, base is destination, `q=p`. For **previous**, top is destination, base is source, `q=1−p`. This makes a previous step the exact visual inverse at complementary progress. Base is full size, opaque, stationary and fitted independently. Each surface includes its paper margins.

Define `E=W(1−q)` and `b=sin(πq)`. Clip the top to [0,E] and the whole result to the stage. At q=0 show only top. At q=1 show only base. At either endpoint remove all lighting, transforms and temporary raster layers as soon as the corresponding live surface is available.

### 2D — paper sliding under the binding

Translate top by `−qW` along binding-local x, no y offset, rotation, scale or text reflow. Cast an ink shadow onto base from E to `E+min(18 U,0.035W)`, alpha `0.14b` at E falling linearly to zero. On the top side draw a 1 U paper edge at alpha `0.36b`. The exposed boundary follows input exactly. Keep chrome still.

### 3D — board-bound leaf

Use a projected plane with a shaded paper edge. Camera center (0,H/2), D = 4W. Use `θ=82°·q`. For texture coordinates `u,v ∈ [0,1]` measured from binding and top, let

```text
zMax = W sin θ
h    = E (1 − zMax/D) − W cos θ
X    = h + u W cos θ
Y    = (v − 0.5) H
Z    = u zMax
x    = X D/(D − Z)
y    = H/2 + Y D/(D − Z)
```

The binding-side translation h lets the turned portion disappear under the binding while the projected free edge stays at E. The free edge comes toward the viewer. Never rotate past edge-on, expose mirrored type or show a second copy of a sentence on the reverse. Use perspective-correct texture sampling, a planar homography or an equivalent mesh within §10 tolerances. Project the page, ink and annotations together. Draw lighting in screen space after projection.

| Layer, back to front | Geometry and opacity |
|---|---|
| Cast shadow on base | Width `min(48 U,0.09W)·b` to the right of E in binding-local space. Peak ink alpha `0.24b` at E, quadratic falloff `(1−distance/width)²`. |
| Top face | Opaque, ink wash `0.06b`. Binding crease from x=0 across `min(E,0.025W)`, ink alpha `0.12b` falling linearly to zero. |
| Rolled paper edge | Width `F=min(E,0.055W·b,32 U)` ending at E. At fractions 0, 0.55, 0.82 and 1 across F use respectively clear, paper at `0.24b`, paper at `0.48b`, ink at `0.12b`. Interpolate linearly. No text on a separate back face. |

Skip bands of zero width. At half turn both tiers reveal exactly half the width. If fast perspective drawing is unavailable, keep the 2D path's geometry and timing contract. Do not substitute a platform page curl, perspective preset or independent push.

## 8. Small interactions and reading continuity

### Sentence and playback

- Drive the active mark from the current document, playback run, section and sentence/chunk identity. Use the host's audible-position event when available. Fetch, synthesis, prebuffer and speculative next sentence never advance the mark. Preserve pause at its assigned sentence. On stop honor the model's retained reading selection. Drop stale run callbacks.
- On a new active range, paint its final line fragments immediately at 35% of target strength, rise to full over **90 ms Out**, and remove the previous mark over **70 ms In**. Repeated identity does nothing. If another event arrives inside 90 ms, remove all obsolete marks and show only the latest at full strength. Never interpolate rectangles across lines, columns or pages. Text and baselines stay fixed.
- Use the theme's highlight background behind glyphs at full strength in reflow. Extend by 2 U horizontally and 1 U vertically, radius 3 U, clipped to the line box and column. Preserve native selection above it. Where a host supports only range attributes, use the exact range. Add a 2 U action rule at the line's leading margin for differentiate-without-color. For a visual PDF, use verified source selections or mapped OCR boxes, in page coordinates, with the host highlight tint at 0.42 alpha and a leading rule. Reproject under crop, rotation and zoom. With no trustworthy mapping, show the active sentence in reflow or transport only. Never guess a rectangle on a scan.
- Follow only in a scrollable reading pane with follow enabled. If the full block lies inside 20–80% of usable H, hold still. Otherwise put its first line at 32% H, clamped to scroll limits, over 180 ms Travel. For a block taller than 60% H use the first line as the test. For distances > 0.8H reposition immediately, then apply the mark. Retarget from displayed offset. Manual scrolling, selection, ink or zoom cancels follow motion immediately. Resume after 2 s without interaction on the next sentence if follow remains enabled, or immediately on explicit recenter. Do not pan a zoomed PDF automatically.
- During a manual preview, continue audio and the underlying authoritative position. Freeze visible marks and suppress follow scroll on the proxies. If speech advances within the source unit, cancellation reveals the latest mark. If speech changes the source unit, revoke the preview immediately and show the authoritative page. At manual commit call the normal section or jump command once and let it handle playing, buffering, paused and unplayable content. Never issue an extra play or seek from animation completion.
- During automatic section changes replace content at the playback event. On a stable header only, a 240 ms linear rule can signal direction. At time fraction t fill `[t², t(2−t)]` of its width with a 2 U action stroke, measured from the binding for next, opposite for previous. Use the same rule for a section jump without another large motion, starting after exchange. Clear at both ends. Skip for repeated events closer than 240 ms, absence of a header or reduced motion.

### Bookmark

Contact compresses the icon to 0.94 about its center on down. On accepted add, reveal the filled ribbon top to bottom over 120 ms Out, and move it from −3 U to zero with Board. On accepted removal, retract the fill bottom to top over 100 ms In. Restore scale with Board on up or cancel. Keep the outline, hit target and count position fixed. Reflect the actual saved state and accessible label immediately on acknowledgment. For a pending write keep the prior state and prevent duplicate requests. On failure restore the prior icon, expose the error and skip the tick. If the command opens a bookmark editor, acknowledge only its successful save.

### Chapter or page scrub

Use the ordered **navigable units**, independent of nested TOC rows and sentence playback progress. Label the rail “Section” or “Page” according to the model. For N ≥ 2, map x between first and last thumb centers to `r=sat((x−start)/(end−start))` where start is on the binding side. Map to zero-based `i=floor(r(N−1)+0.5)`. Disable for fewer than two units or zero track length.

| Phase | Behavior |
|---|---|
| Grab | A 12 U thumb grows to 16 U with Contact within a fixed ≥ 44 U target. Use the larger native minimum where applicable. Show a preview label 8 U above the thumb, clamped inside the window, over 80 ms Out. |
| Drag | Thumb follows r exactly. Show one-based unit number and available title immediately. After 100 ms on the same i, allow one cached thumbnail. Invalidate old requests on index change. No audio seek, OCR, position write or repeated haptic. |
| Release | Snap thumb to `i/(N−1)` over 100 ms Out. Issue one jump if changed, even for adjacent units. Hide label over 80 ms In. A release on the current unit preserves its sentence and offset. |
| Keyboard and assistive input | Focused rail arrows step in visual direction. Home/End target first/last. Enter commits, Escape cancels. Commit a held-key preview on key-up. Accessibility increment/decrement commits one logical step immediately. Announce the target label. |
| Cancel | Capture loss, Escape, document replacement or invalid geometry restores the current authoritative thumb immediately. Drop all preview work. |

### Theme

Preview only the swatch on hover or keyboard focus. On explicit selection, exchange paper, surfaces and decorative color roles over **180 ms Blend**. Keep one glyph layer. For each foreground/background pair choose the endpoint foreground with higher contrast against the interpolated background, switching at most once. If either direction cannot preserve the lower of the two endpoint contrast ratios throughout, switch that pair atomically at 90 ms. Keep selection, highlight and focus legible. Increased contrast uses an immediate palette swap. No radial flash, zoom, repagination, document inversion or audio restart. Rapid choices retarget from the displayed palette. During a spatial transition apply the latest requested palette once at rest. An accessibility change takes precedence immediately.

## 9. Accessibility, resizing and rendering limits

### Motion preference

Use the strongest live restriction across OS accessibility, app preference, injected style, environment and disabled animation scale. Resolve again when any changes. A saved theme cannot disable a live restriction. The app-level reduced option must work even without a platform signal. Full motion values use 1× timing. For a required positive host duration multiplier M, sample timed paths and springs at elapsed time divided by M. Keep direct manipulation, velocity measurement, input thresholds, input cadence and audio clocks unchanged.

| Interaction | Reduced motion or animations disabled |
|---|---|
| Hover, focus, selection and press | Static outline, check, pressed fill and focus cue. No movement, parallax, sweep, sensor input, shadow travel or decorative loop. |
| Open, return, steps, jumps and edge | Instant content change on accepted action. Same drag thresholds and direction, with a fixed “Next …” or “Previous …” label and target number while tracking. No proxy movement, dissolve, resistance motion or simulated turn. At a boundary show the fixed boundary state. |
| Speech and recenter | Immediate range replacement and instantaneous minimum scroll to bring the active line into the safe band. No moving rule. |
| Bookmark, scrub and palette | Static filled state, directly controlled thumb and label, immediate palette. No spring, animated preview or delayed reveal. |
| Preference changes mid-flight | Drop decorative layers immediately. Keep a held gesture logical and resolve on release. Finish a released decision once at its chosen endpoint. An unready open keeps a static status until valid. Re-enabling motion affects future interactions only. |

Reduced motion retains function, announcements and independently enabled tactile feedback. Keep proxies out of hit testing, focus order and accessibility trees. Never move keyboard focus with hover. Announce one resulting position on manual navigation, with no per-frame announcements or competing spoken feedback during narration.

### Layout and resource changes

| Event | Required behavior |
|---|---|
| Resize, rotation, split ratio, font metrics, direction or layout change | Cancel a held preview at its source. Resolve a released decision once without further motion. Finish book travel at its requested valid route. Invalidate all old geometry. Restore by stable text/fragment anchor plus line offset or page-space center and zoom, clamped to new bounds. Recompute highlight after layout. |
| Different page sizes or scans | Fit each independently in the same stable viewport. Use actual page raster even without text. Missing raster uses a labeled paper placeholder. Never enlarge a thumbnail into a false final page or reuse the previous scan. Post-commit OCR follows existing preferences only. |
| Late image, OCR, EPUB assets or annotations | Key work by document, revision, unit, layout, scale and generation. Keep frozen preview geometry. On success replace at rest in registration, 100 ms Blend for a placeholder, immediate for a sharper version. Recompute ranges after text revision. Discard stale completions. |
| Slow frames, low power or memory pressure | Prefer flat motion for the next transaction under low power, serious thermal pressure, or two consecutive presentation intervals > 1.5× nominal during a turn. Restore eligibility after 2 s without pressure and a clean flat transaction. On critical pressure discard proxies immediately and use the reduced spatial path for the current intent. Audio and input take priority. |

Target the display cadence, including 60, 90 and 120 Hz (16.67, 11.11 and 8.33 ms budgets). Present direct input on the next available frame. Sample elapsed time after missed frames without replaying them. Keep only the current and candidate viewport surfaces per visible pane, no entire chapter bitmap, no animation-triggered OCR, layout, file I/O or per-frame PDF rasterization. Keep preview resources transient and local. Stop the frame source at rest. A protected surface that cannot be captured uses the fixed indicator and immediate live replacement.

## 10. Phase 2 handoff and acceptance

Treat §§2–9 as a single reference for tokens, intent resolution, transaction lifetime and sampled poses. Phase 2 should map each host's existing input, navigation callback, readiness, accessibility and drawing capabilities onto these rules. Keep renderer choice out of navigation decisions. Compare the same timestamped traces across hosts before tuning any platform. Device testing remains a later phase.

| Reference trace (1×) | Expected result |
|---|---|
| W=1000 U, LTR, dx=−187.2 U after slop, stationary release | j=+0.24. Complete to next. 3D duration 269.6 ms, p=0.62 at half duration. At dx=−187.122 U and v=0 cancel. |
| Same width, RTL, dx=+62.4 U, vx=+1560 U/s | j=+0.08, v=2. Complete to next in 204.865 ms in 3D, p≈0.59122 halfway. A 0.049 flick at v=4 cancels. |
| p=0.42, v=−1 | Cancel in 115.323 ms, p≈0.19558 halfway. No navigation. At p=0.30, v=−0.70 also cancel by projection. |
| Catch next at j=0.60, LTR, W=1000 U. Move right 624 U from catch, then hold 80 ms and release | j=−0.20. Previous preview, then cancel. One more 78 U right before the hold gives j=−0.30 and commits previous once. |
| W=1000 U, q=0.5 | E=500 U, θ=41°, D=4000 U, h≈−336.717 U, zMax≈656.059 U. Projected texture midpoint x≈44.268 U from binding. At q=0.25, E=750 U, screen x=250 U in RTL. |
| Next at p=0.25 vs previous at p=0.75 with the same two pages swapped | Same physical image and lighting. No gap at binding or free edge. Exact rest at both ends. |
| Five-unit rail, RTL, centers x=900 → 100 U, pointer x=600 U | r=0.375, i=2, label 3 of 5. Cancel keeps the current sentence. |
| Scan between two text pages, stale OCR returns after another step | Scan remains reachable. No speculative OCR, false text mark, skipped page or stale replacement. |
| Pause on an EPUB fragment, turn halfway, rotate. Repeat with Reduce Motion toggled after release | First case retains source fragment and pause. Second resolves exactly once at the chosen endpoint without residual movement. |

For the same inputs at the same timestamps require identical logical decisions and counts, progress within 0.001, geometry within 0.5 U, angles within 0.1°, opacity within 0.01 and visible completion within one refresh interval. Compare on equivalent layouts and tiers. Allow font rasterization and native hardware feedback to differ.

Validate both directions, first and last unit, one-unit documents, short flicks, long holds, cancellation after 90%, rapid key changes, loss of capture, mouse selection, Pencil ink, pan-to-edge, web links, split resizing, failed opens, missing return covers, slow rendering, speech races and live reduced motion. At rest verify one focus target, no leftover masks or shadows, no unintended scroll, no duplicate save, no idle animation work and no session action from a canceled preview.
