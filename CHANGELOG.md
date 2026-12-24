## 10.0.0-beta.2

The second beta (a prerelease). Moves to the Bugsee Android SDK 7.7.0, the iOS SDK 7.2.0 and the Bugsee Gradle plugin 4.1.2, and adds the
`videoIncluded` choice per report. Existing 9.x apps should still stay on 9.x (`doc/migration-from-9x.md`).

### Next release (not yet versioned)

This is NOT part of 10.0.0-beta.2 (already published): it moves under the next version's heading at the version bump (PLAN.md release checklist, step 3).

* **`Bugsee.addNetworkEvent(BugseeNetworkExchange)`**: reports one finished network exchange the app observed itself, for a stack neither the `dart:io` capture
  nor the SDK's own interception records (gRPC, a WebSocket handshake, a platform channel; `cupertino_http`/`cronet_http` only where the SDK's
  interception does not reach them). There is no deduplication. It completes with `true` when the exchange was accepted into the
  same pipeline as `installNetworkCapture` (Dart filter, launched and `capture.network` gate, bounded queue, `requiresFiltering = true`, URL
  hygiene, body-size limit, never Bugsee's own hosts), and works whether or not the capture is installed. The SDK is told the mechanism is `manual`.
  An invalid exchange is a `BugseeArgumentException`.
* **`Bugsee.setBreadcrumbFilter`** (`BugseeBreadcrumbFilter`): a Dart filter every breadcrumb passes before it is recorded, to redact the
  breadcrumbs the SDK makes itself (since 7.6.0 both SDKs already sanitize an `http` crumb's `url` query unless `captureNetworkUseDefaultSanitizer` is off; the filter covers the rest, `doc/network.md` Privacy 6) and the ones `Bugsee.addBreadcrumb` adds.
  It returns the breadcrumb (edited or not) or `null` to drop it, and may be async. **It fails closed**: a throw, an invalid return or no answer
  within 8 s drops the breadcrumb, never records the original. The plugin installs the SDK's own breadcrumb filter (`Bugsee.setBreadcrumbFilter`)
  only while a Dart filter is set (`setBreadcrumbFilter(null)` removes it), so an app that sets no Dart filter keeps that native slot. This reverses
  the earlier rule that the native filter slots stay the app's, for breadcrumbs only and only when the app opts in. Setting a Dart filter **replaces a native breadcrumb filter the app installed earlier** (on Android also the manifest
  `com.bugsee.filter.breadcrumb` one, for the process) and `null` leaves no breadcrumb filter: install the native one again. Set it before `Bugsee.launch`; crumbs recorded
  earlier (Android auto-init) are unfiltered. Each dropped crumb costs Android one pooled entry for the session (SDK-side). Each breadcrumb is one round trip to Dart. `BugseeBreadcrumb.message` is nullable (the SDKs' own crumbs carry none: they reach the filter with the values in `data`; the message is `null` on Android and an empty string on iOS); `Bugsee.addBreadcrumb` still needs a message. This is a source-breaking change from 10.0.0-beta.2: code that reads `crumb.message` as a non-null `String` needs a null check. A crumb that is dropped because 32 are already waiting for a slow filter is logged once natively on Android.
* `Bugsee.deleteCollectedDataOnDevice({includingIntermediate, includingBundles})` deletes the data the SDK collected on the device and completes with the
  SDK's result. Destructive; the SDK must be stopped, otherwise a new `BugseeNotStoppedException` is thrown and nothing is deleted. At Android 7.7.0
  and iOS 7.2.0 both SDKs delete the recorded capture whatever the flags say; `includingIntermediate` adds the report snapshots and `includingBundles`
  the finished report bundles (both default to false; on iOS a bundle that is uploading or still being bundled is kept and the result is `false`: call again once it has finished). Await the Future before `launch`: on Android a launch that starts first makes the deletion skip (the result is `false`).

### Features

* `videoIncluded` leaves the captured video out of one report: `Bugsee.upload(..., videoIncluded: false)`,
  `Bugsee.reportException(..., videoIncluded: false)`, `ReportProxy.setVideoIncluded` and `CreatedReport.setVideoIncluded` (new in Android 7.7.0
  and iOS 7.2.0).
* `Bugsee.testNativeCrash()` crashes the app on purpose with the native SDK's own test crash (Android `Bugsee.testCrash()`, iOS `+[Bugsee testCrash]`), to check
  native crash capture end to end; the report is sent on the next launch (on iOS only from a real device with no debugger attached, never from the simulator; `doc/api-surface.md`). Not in the already published 10.0.0-beta.2 package: it ships with the next release.
* `BugseeOptions.detectExitMemoryLimit` (`detect.exit.memory_limit`, Android only: records exits by the Android 17 memory limiter; the SDK default is on).

### Changes

* **Attachment limits follow the SDKs:** a report holds at most 5 attachments of at most 3 MiB each on both platforms (the wrapper allowed
  1000 per report and 20 MiB per file). A file over the limit is a `ReportAttachmentException`; `addAttachmentBytes` stays capped at 1 MiB.
* Android 7.7.0 refuses `createReport` and `upload(report)` unless Bugsee is launched.
* `com.bugsee.option.capture.logs.allsources` (only reachable through `BugseeOptions.custom`) is deprecated by Android 7.7.0 and has no effect there.

### Fixes

* **iOS report handlers:** the iOS SDK 7.2.0 calls live report handlers on a background queue, not the main thread. The wrapper now asks the SDK
  whether a report is live (`+[Bugsee reportHandlerCompletionAwaited]`, bugsee-cocoa#355) instead of reading the thread, so live reports keep the
  full handler window instead of the short recovery one.

### Requirements

* Bugsee Android SDK 7.7.0 (`bugsee-android`, `-ndk`), the **Bugsee Gradle plugin 4.1.2** applied by the app (4.1.2 scrubs credentials from the
  symbol-upload output), iOS SDK 7.2.0 through Swift Package Manager. Flutter 3.50.0 / Dart 3.14, as before.

## 10.0.0-beta.1

A rewrite for the Bugsee 7.x native SDKs (Android 7.6.1, iOS 7.1.0). **The first beta (a prerelease, published on pub.dev).** Existing 9.x apps
should stay on 9.x: there is no compatibility layer (the decision is open), see `doc/migration-from-9x.md`.

### Known gaps

* Symbolication was exercised end to end on apidev (obfuscated release builds on an iPhone XS and an Android phone): Android, including Dart 3.14 stacks, and iOS native
  crashes are symbolicated; **iOS Dart exceptions stayed raw** because of a backend symbol-lookup collision (fixes in review: bugsee-appserver#280, bugsee-background-worker#182).
  The production endpoint was not used (`doc/verification.md` scenario 11). The harness's own read-back of the backend and its other later checks have not run on a device or backend; the results were read by hand.
  On iOS the Dart `.symbols` file and the `App.framework` dSYM share one UUID, so the documented upload flow can leave Dart frames raw until those fixes are deployed (README, symbols section).

### Features

* **Launch and configuration.** `Bugsee.launch(token, {options})` returning `LaunchResult` (`launched`, `alreadyRunning`, `deferred`),
  `waitUntilLaunched`, `stop`, `status`, `statusChanges`, `getStatus`, `isLaunched`, `getLaunchOptions`, `getHostLaunchOptions`.
  `BugseeOptions` has a typed, documented field for each of the 100 options the SDKs register, generated from the manifests they
  publish (enums carry the SDK's internal value); an unknown key or a wrong type is an `ArgumentError` before the SDK sees it.
* **Data.** Attributes (`setAttribute`, `getAttribute`, `getAllAttributes`, `clearAttribute`, `clearAllAttributes`), the user identifier,
  `event`, `trace`, `log`, `addBreadcrumb`, `notify`, blackout (`startBlackout`, `endBlackout`, `isBlackout`), `showReportDialog`, `upload`.
* **Reports.** `setReportHandler` / `reportHandler` with `ReportProxy` (before and after callbacks, edits to summary, description,
  severity, labels and attributes), report attachments and annotated screenshots (path-first, no bytes cross the bridge, `addAttachmentBytes`
  up to 1 MiB), `Bugsee.createReport({timeToLive})` returning a `CreatedReport`, and the `lifecycleEvents` stream.
* **Privacy.** The `BugseeSecureView` widget, and the Flutter widget tree in reports (boxes and type names only, no text, keys or semantics;
  a secure view is one node) answered synchronously from a native snapshot cache; `Bugsee.captureViewHierarchy()`. A walk of the tree that
  follows a quiet stretch runs in slices of a few milliseconds from timers, so a big screen no longer holds the UI isolate for the whole walk;
  a frame that arrives abandons it and it starts over (with the same node, byte and depth limits and no time cut, the payload is byte for
  byte the one a single walk makes; a quiet walk may spend up to 100 ms in total where a walk in one piece has 12 ms, so a big screen can
  come out complete from slices and cut from one piece).
* **Dart errors.** `logException`, `logUnhandledException`, `reportException`; opt-in `installErrorHandlers` (chained, restored, once per
  error, rate limited, **error reports by default**, `reportAsCrash: true` for crash reports), `errorHandlersActive`, `runGuarded`,
  `listenToIsolateErrors`; obfuscated (`--split-debug-info`) stacks are sent untouched for the backend to symbolicate.
* **Network.** Opt-in `installNetworkCapture` records `dart:io` HTTP traffic (`package:http`, dio's default adapter, `Image.network`, ...)
  and hands it to the SDK through the wrapper channel with the SDK's body options and sanitizer; `setNetworkFilter` is a Dart-side,
  fail-closed filter that runs first; `networkCaptureStats`.
* **Logs.** Opt-in `installLogCapture` records `print` (in a zone: `runWithLogCapture`, `runGuarded`) and `debugPrint`; `forwardLog` for your
  own logging; `setLogFilter` (fail closed); `logCaptureStats`. Recorded with the plugin's own source (`Custom`), not as `Bugsee.log`.
* `bugseeFlutterVersion`, so the feedback package can check it runs with the core it was released with.
* The in-app feedback chat is the separate package `bugsee_flutter_feedback`, released in lock-step.
* The wrapper registers with the SDK before it can launch (an Android content provider at `initOrder` 200; iOS `+load`), so reports recovered
  after a crash carry the wrapper identity.
* Development only: the device verification harness (`scripts/device/`) and the verification app are not published; its results are in `doc/verification.md`, which ships with the package like the other pages in `doc/`.

### Breaking changes from 9.x

* A new API: `Bugsee.launch` returns `LaunchResult` and takes `BugseeOptions` (no `AndroidLaunchOptions` / `IOSLaunchOptions`, no
  `appRunCallback`); email becomes the user identifier; attachments move to the report handler; secure rectangles are replaced by
  `BugseeSecureView`; `pause` / `resume` are replaced by blackout; `relaunch`, the appearance system, `setApplicationVersion`,
  `registerNetworkEvent`, `BugseeIgnoreSecureView` and the test-crash calls are removed. Network, log and error capture are opt-in.
  The full mapping is in `doc/migration-from-9x.md`.
* The Dart log, network and lifecycle types are new (`BugseeLogEvent.message` instead of `text`, `LifecycleEvent` instead of
  `BugseeLifecycleEventType`, `ReportSeverity` instead of `BugseeSeverityLevel`).

* **Log lines keep the time they were printed** on both platforms (the SDKs' wrapper-channel timestamp overloads, bugsee-android#299 and
  bugsee-cocoa#265): a line a slow filter or a long queue delayed is no longer recorded late. Fixed with the Android 7.5.0 move: the black
  `SurfaceView` report screenshot (#316) and the attachment re-check (#309) are fixed in the SDK, and the wrapper's undo of a late add stays as a safety net.

### Requirements

* Flutter 3.50.0 or newer, Dart 3.14 or newer (the 10.0 major moves the floor to the release with Direct Interop, Android Gradle Plugin 9 and `material_ui`; it was 3.41.0 / 3.11, the first where a SwiftPM-only plugin resolves on Linux and Windows).
* Android: the SDK's startup hold is on (`com.bugsee.wrapper-hold`): capture is blacked out from process start until the first Flutter frame is up and the secure rectangles are published (about 1 s after it). Time caps bound the hold (10 s after the last engine that attached before a frame, 20 s with none, 60 s at most), so a hold that a cap ends does not guarantee that Dart had published its secure rectangles: the cap is a safety limit, not a privacy guarantee. The first seconds of a session are not recorded.
* Android: turn on the native symbol upload with `bugsee { ndk { enabled.set(true) } }` (the plugin has it off; without it native crashes
  in release builds are unreadable), see README "Debug symbols" (also the Dart and iOS symbols, which are uploaded by hand).
* Android: `minSdk` 21, JDK 17 or 21, the Bugsee Gradle plugin 4.1.1 applied by the app (mandatory; no Gradle ordering workaround any more,
  [bugsee-android-gradle-plugin#33](https://github.com/bugsee/bugsee-android-gradle-plugin/issues/33) is fixed in 4.1.0).
* iOS: 15.0 or newer, Swift Package Manager only (no CocoaPods).

### Known gaps

* Verified on Android emulators and iOS simulators, plus integration tests (not the device harness) on one physical Android 14 device, an iPhone XS and an iPhone 16 Pro. On the
  phones some tests failed or were not run (`view_hierarchy_test` fails on the debug builds of the Android device and the iPhone XS and passes in profile builds; the iPhone 16 Pro ran only
  `attachments`, `network` and `logs`), and the harness's iOS crash matrix ran on an iPhone XS (recovered reports of native signals, Objective-C exceptions and a Swift trap; a raised signal 7 (SIGEMT on iOS, not SIGBUS) leaves no report; SIGBUS is not yet measured on a device), while iOS exception bundles (the Dart routes) were not run on a phone. The iOS simulator slice has no crash reporter and
  files no logged exceptions. Details: PLAN.md, doc/verification.md.
* Not exposed: APM transactions and spans, the appearance system, `relaunch`.
* See `PLAN.md` for the open decisions and the full list.
