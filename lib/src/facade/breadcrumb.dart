// A breadcrumb the app records itself, and the filter that sees every breadcrumb. Public.
import 'dart:async';

/// How serious a breadcrumb is.
///
/// Crosses the bridge as the NAME, not a number: the two SDKs number their levels differently
/// (Android `Breadcrumb.Level` debug 1 .. fatal 5; iOS `BugseeLogLevel` error 1 .. debug 4, with
/// no `fatal`), so no single integer means the same on both, and each native side maps the name
/// itself. iOS stores [fatal] as `error`.
enum BreadcrumbLevel {
  debug,
  info,
  warning,
  error,

  /// Android has a rung for this; iOS records it as [error].
  fatal;

  /// The level for a name, or `null`.
  static BreadcrumbLevel? fromName(String? name) {
    for (final l in values) {
      if (l.name == name) return l;
    }
    return null;
  }
}

/// A trail entry the app adds to the report ("opened the cart", "navigated to /settings").
///
/// The SDK stamps the time. [data] takes what event parameters take (strings, numbers, bools,
/// null, lists and maps of them).
final class BugseeBreadcrumb {
  const BugseeBreadcrumb({
    required this.category,
    this.message,
    this.level = BreadcrumbLevel.info,
    this.type = 'default',
    this.data,
  });

  /// A short grouping, e.g. `navigation`, `ui`, `http`.
  final String category;

  /// The text. `null` on a crumb the SDK made without one (its own `http`, navigation and gesture
  /// crumbs carry their values in [data]): on Android the filter sees `null`, on iOS an empty string (the
  /// SDK sets `message ?: @""`); do not rely on `message == null` to spot an SDK crumb. It may keep it as is.
  /// [Bugsee.addBreadcrumb] needs one.
  final String? message;
  final BreadcrumbLevel level;

  /// The kind of entry, e.g. `default`, `user`, `navigation`, `error`.
  final String type;

  /// Extra values for the entry.
  final Map<String, Object?>? data;
}

/// The app's breadcrumb filter ([Bugsee.setBreadcrumbFilter]): receives each breadcrumb before it is
/// recorded, and returns it (possibly edited, as a new [BugseeBreadcrumb]) to keep it, or `null` to
/// drop it. May be asynchronous.
///
/// It sees the breadcrumbs the SDK makes itself (since 7.6.0 both SDKs already run the default query
/// sanitizer on an `http` crumb's `url`, unless `captureNetworkUseDefaultSanitizer` is off; use the
/// filter for what that does not cover) and the ones [Bugsee.addBreadcrumb] adds. **It fails closed**: a filter that throws, returns
/// anything but a valid [BugseeBreadcrumb] or `null`, or has not answered within
/// 8 seconds drops the breadcrumb; the original is never recorded after a
/// failure. Keep it quick and do not call [Bugsee.addBreadcrumb] from it (that breadcrumb would be
/// filtered too).
///
/// Setting it REPLACES a native breadcrumb filter the app installed earlier (on Android also the
/// manifest `com.bugsee.filter.breadcrumb` one) and `null` leaves no breadcrumb filter: the earlier
/// one does not come back. Set it before [Bugsee.launch]; breadcrumbs recorded before are unfiltered.
typedef BugseeBreadcrumbFilter = FutureOr<BugseeBreadcrumb?> Function(
  BugseeBreadcrumb breadcrumb,
);

/// How long a [BugseeBreadcrumbFilter] gets to answer, then the breadcrumb is dropped. Shorter than
/// native's own deadline (9 s, inside the iOS SDK's 10 s): `test/breadcrumb_filter_drift_test.dart`
/// compares them.
const Duration breadcrumbFilterDartDeadline = Duration(milliseconds: 8000);
