## 10.0.0-beta.2

Released in lock-step with `bugsee_flutter` 10.0.0-beta.2; the first version of this package on pub.dev.

* Over the feedback modules of the Android SDK 7.7.0 (`com.bugsee:bugsee-android-feedback`) and the iOS SDK 7.2.0 (`feedback-spm`).
* No API change since 10.0.0-beta.1.

## 10.0.0-beta.1

The first version, released in lock-step with `bugsee_flutter` (same version number). **The first beta (a prerelease; tagged, never published to pub.dev).**

* The in-app feedback chat as a separate package, so apps that never show it do not carry its UI (SwiftUI on iOS, Jetpack Compose on Android).
* `BugseeFeedback.show`, `setGreeting`, `isAvailable`, and the `messagesReceived` and `messageSent` streams (they fire only while the chat is
  on screen), over the feedback modules of the 7.x SDKs (`com.bugsee:bugsee-android-feedback` 7.6.1, `feedback-spm` 7.1.0). Errors are
  `BugseeFeedbackException`s with a `reason` (`notRegistered`, `incompatibleCore`, `nativeError`).
* Replaces the 9.x `Bugsee.showFeedbackUI`, `setDefaultFeedbackGreeting` and `setNewFeedbackMessagesCallback`.
* Nothing to configure beyond adding the package next to `bugsee_flutter` at the same version: the module registers itself (Android through the
  SDK's own provider or the Gradle plugin's injected call, iOS through its own `+load` registrar).
* Requirements are those of `bugsee_flutter` (Flutter 3.50.0, the Bugsee Gradle plugin on Android, iOS 15.0 with Swift Package Manager).
* Known gaps: verified on an Android emulator and an iOS simulator only (no real token: sending and receiving messages was not exercised);
  the chat's appearance is not exposed; bugsee-cocoa#291 (listener ordering in the add-on) is worked around.
