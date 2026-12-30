import 'dart:async';

import 'package:clock/clock.dart';

/// A timer for a delay that is longer than a browser timer can hold.
///
/// That is 2^31-1 ms, about 24.8 days; a longer delay overflows and can end at
/// once. This one waits in steps of at most [maxStep], and reads the time left
/// from the clock at each step.
class SteppedTimer implements Timer {
  /// Calls [_onDone] after [_delay], and with [repeats] again after every
  /// further [_delay].
  SteppedTimer(this._delay, this._onDone, {this.repeats = false}) {
    _waitUntil(clock.now().add(_delay));
  }

  /// The longest delay of a single browser timer here.
  static const maxStep = Duration(days: 24);

  /// Whether this is a periodic timer.
  final bool repeats;

  final Duration _delay;
  final void Function() _onDone;

  late Timer _step;
  var _isActive = true;
  var _tick = 0;

  void _waitUntil(DateTime due) {
    final left = due.difference(clock.now());
    _step = left > maxStep
        ? Timer(maxStep, () => _waitUntil(due))
        : Timer(left, _end);
  }

  void _end() {
    _tick++;
    if (repeats) {
      _waitUntil(clock.now().add(_delay));
    } else {
      _isActive = false;
    }
    _onDone();
  }

  @override
  void cancel() {
    _isActive = false;
    _step.cancel();
  }

  @override
  bool get isActive => _isActive;

  @override
  int get tick => _tick;
}
