// Installs the capture, keeps the policy current, owns the pipeline. Internal; the `Bugsee`
// facade is a thin layer over it (through `BugseeRuntime`).
import 'dart:async';
import 'dart:io' show HttpOverrides;

import '../errors.dart';
import '../launch.dart' show BugseeException;
import '../status.dart';
import 'http_capture.dart';
import 'network_event.dart';
import 'network_exchange.dart';
import 'network_pipeline.dart';
import 'network_policy.dart';

final class NetworkCaptureService {
  NetworkCaptureService({
    required NetworkSend send,
    required this._loadPolicy,
    required this._ensureAttached,
    required this._statuses,
    required this._supported,
    bool dropRedirectStage = false,
    void Function(String message)? warn,
    NetworkPipeline Function(NetworkSend send, NetworkPolicy Function() policy)?
    pipelineFactory,
  }) : _warn = warn ?? ((_) {}) {
    pipeline =
        (pipelineFactory ??
        (send, policy) => NetworkPipeline(
          send: send,
          policy: policy,
          dropRedirectStage: dropRedirectStage,
        ))(send, () => _policy);
    controller = HttpCaptureController(
      policy: () => _policy,
      record: pipeline.submit,
    )..active = false;
  }

  final Future<NetworkPolicy> Function() _loadPolicy;
  final void Function() _ensureAttached;
  final Stream<BugseeStatus> Function() _statuses;
  final bool Function() _supported;
  final void Function(String) _warn;

  late final NetworkPipeline pipeline;
  late final HttpCaptureController controller;

  NetworkPolicy _policy = NetworkPolicy.off;
  BugseeHttpOverrides? _overrides;
  HttpOverrides? _probedCurrent;
  StreamSubscription<BugseeStatus>? _statusSubscription;
  int _generation = 0;
  bool _warnedUnsupported = false;
  bool _warnedManualUnsupported = false;

  /// `Bugsee.addNetworkEvent` was used: the policy is kept current whether or not the capture is
  /// installed (and stays so after an uninstall).
  bool _manual = false;
  Future<void>? _refreshing;

  /// The policy in force (for tests and diagnostics).
  NetworkPolicy get policy => _policy;

  /// Whether the capture is installed and active.
  bool get installed => controller.active && _overrides != null;

  /// Installs the capture; idempotent. Returns whether it is in effect.
  ///
  /// Chains to the overrides in effect now ([HttpOverrides.current]); a second call while this
  /// capture is still the one in effect does nothing, and one after the app replaced the overrides
  /// without chaining re-installs it in front of the app's.
  bool install() {
    if (!_supported()) {
      if (!_warnedUnsupported) {
        _warnedUnsupported = true;
        _warn(
          'Bugsee network capture runs on Android and iOS only; nothing was installed',
        );
      }
      return false;
    }
    final current = HttpOverrides.current;
    // Inside `HttpOverrides.runZoned`/`runWithHttpOverrides` the current overrides are the zone's,
    // not the global ones: chaining to them and making that chain global would leak a scope into
    // the whole isolate. Call it from the root zone (main).
    if (!identical(current, Zone.root.run(() => HttpOverrides.current))) {
      throw const BugseeException(
        'installNetworkCapture was called inside a zone that scopes its own HttpOverrides; call it from the root zone (main, before runApp)',
      );
    }
    // Probing creates a real client through the app's overrides, so it is done once per set of
    // overrides in effect: a repeated call with the same ones answers from the first probe.
    if (installed &&
        (identical(current, _probedCurrent) || isHttpCaptureInEffect())) {
      _probedCurrent = current;
      return true;
    }
    _probedCurrent = null;
    controller.active = true;
    final overrides = BugseeHttpOverrides(controller, current);
    HttpOverrides.global = overrides;
    _overrides = overrides;
    // A (re)install believes nothing until the SDK's status and options are read: after an
    // uninstall the policy may be stale (the SDK stopped meanwhile), and a request opened before
    // the read completes would be recorded only to be refused by the SDK's own gate.
    _policy = _policy.notAccepting();
    _listenToStatus();
    _ensureAttached();
    unawaited(refreshPolicy());
    return true;
  }

  void _listenToStatus() {
    if (_statusSubscription != null) return;
    _statusSubscription = _statuses().listen((status) {
      // A stop takes effect at once; a launch is believed only once the options are read.
      if (status != BugseeStatus.launched) _policy = _policy.notAccepting();
      unawaited(refreshPolicy());
    }, onError: (Object _) {});
  }

  /// Reports an exchange the app observed itself (`Bugsee.addNetworkEvent`). Throws
  /// [BugseeArgumentException] for a clearly invalid one; otherwise never throws. Completes with
  /// whether the pipeline took it (the SDK is launched, `capture.network` is on, the URL is not
  /// Bugsee's own, the queue had room); the filter may still drop it afterwards.
  static const _manualWait = Duration(seconds: 2);

  Future<bool> addExchange(BugseeNetworkExchange exchange) async {
    final uri = validateExchange(exchange);
    try {
      if (!_supported()) {
        if (!_warnedManualUnsupported) {
          _warnedManualUnsupported = true;
          _warn(
            'Bugsee.addNetworkEvent works on Android and iOS only; the exchange was dropped',
          );
        }
        return false;
      }
      if (!_manual) {
        _manual = true;
        _listenToStatus();
        if (!installed) unawaited(refreshPolicy());
      }
      // Idempotent while it succeeds; tries again after a failed background start.
      _ensureAttached();
      // A read in flight (the first one, or one a status change started) is waited for: the
      // answer must be about the SDK as it is now. A newer one may follow the one just awaited.
      // The wait is bounded: the caller's request path must not depend on the platform thread.
      final deadline = DateTime.now().add(_manualWait);
      Future<void>? pending;
      while ((pending = _refreshing) != null) {
        final left = deadline.difference(DateTime.now());
        if (left <= Duration.zero) return false;
        var timedOut = false;
        await pending!.timeout(
          left,
          onTimeout: () {
            timedOut = true;
          },
        );
        if (timedOut) return false;
        if (identical(_refreshing, pending)) _refreshing = null;
      }
      final policy = _policy;
      if (!policy.accepting || policy.isOwnTraffic(uri)) return false;
      final events = exchangeEvents(
        exchange,
        uri,
        id: controller.nextId(),
        policy: policy,
        now: DateTime.now(),
        nowMicros: monotonicMicros(),
      );
      return pipeline.submitAll(events, mechanism: NetworkWire.manualMechanism);
    } catch (_) {
      return false;
    }
  }

  /// Stops capturing. Restores the overrides that were in place before, when this capture is still
  /// the one set; if the app chained over it, it stays in the chain and forwards without recording
  /// (removing a link of someone else's chain is not ours to do).
  void uninstall() {
    final overrides = _overrides;
    controller.active = false;
    controller.generation++;
    _generation++;
    _probedCurrent = null;
    // Events already captured (and already through the filter) are still handed to the SDK: the
    // app asked to stop recording, not to lose what it recorded. The SDK's own gate drops them if
    // it is no longer launched.
    if (overrides != null && identical(HttpOverrides.current, overrides)) {
      HttpOverrides.global = overrides.previous;
    }
    _overrides = null;
    final sub = _statusSubscription;
    _statusSubscription = null;
    // `addNetworkEvent` needs the status and the policy with no capture installed.
    if (_manual) {
      _statusSubscription = sub;
      unawaited(refreshPolicy());
    } else if (sub != null) {
      unawaited(sub.cancel());
    }
  }

  /// Reads the SDK's status and options again. A newer call supersedes an older one still in
  /// flight; a failure to read leaves nothing accepted (fail closed).
  Future<void> refreshPolicy() {
    if (!installed && !_manual) return Future<void>.value();
    final generation = ++_generation;
    return _refreshing = _read(generation);
  }

  Future<void> _read(int generation) async {
    NetworkPolicy next;
    try {
      next = await _loadPolicy();
    } catch (_) {
      next = _policy.notAccepting();
    }
    if (generation == _generation && (installed || _manual)) _policy = next;
  }

  void setFilter(BugseeNetworkFilter? filter, Duration timeout) {
    if (timeout <= Duration.zero || timeout > const Duration(minutes: 5)) {
      throw const BugseeArgumentException(
        'timeout',
        'the filter timeout must be positive and at most 5 minutes',
      );
    }
    pipeline.setFilter(filter, timeout);
  }
}
