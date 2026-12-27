import 'dart:async';

/// A minimal FIFO async mutex: operations queued with [run] execute one
/// at a time, in call order, even when each awaits internally.
///
/// Phase 4: the Windows engine's start/stop and the controller's
/// teardown paths were unserialized, so a disconnect racing a connect
/// interleaved route/proxy/process teardown with the next session's
/// setup. One shared lock (instead of a copy of the kill switch's
/// private chain per class) keeps that serialization in one tested
/// place.
///
/// Not reentrant: an operation must never [run] another operation on
/// the same lock and await it — that deadlocks by construction.
/// Callers that compose (engine start calling its own stop) use an
/// unlocked internal body and lock only at the public boundary.
class AsyncLock {
  Future<void> _chain = Future<void>.value();

  /// Queues [op] behind every previously queued operation. The
  /// returned future completes with [op]'s result or error; a failed
  /// operation never poisons the queue for the next caller.
  Future<T> run<T>(Future<T> Function() op) {
    final result = _chain.then((_) => op());
    _chain = result.then((_) {}, onError: (_) {});
    return result;
  }
}
