import 'dart:async';
import 'dart:collection';

/// Asynchronous multiple-reader, single-writer fair lock for single-process
/// database synchronization.
///
/// - Multiple concurrent readers may enter simultaneously when no writer is
///   active or queued.
/// - Writers wait for active readers and other writers, preventing write-write
///   races and ensuring queued writers are not starved by continuous readers.
class AsyncRwLock {
  int _activeReaders = 0;
  bool _writerActive = false;
  final Queue<_LockWaiter> _waitQueue = Queue<_LockWaiter>();

  /// Executes [action] while holding a shared read lock.
  Future<T> read<T>(Future<T> Function() action) async {
    await _acquireRead();
    try {
      return await action();
    } finally {
      _releaseRead();
    }
  }

  /// Executes [action] while holding an exclusive write lock.
  Future<T> write<T>(Future<T> Function() action) async {
    await _acquireWrite();
    try {
      return await action();
    } finally {
      _releaseWrite();
    }
  }

  Future<void> _acquireRead() {
    if (!_writerActive && _waitQueue.isEmpty) {
      _activeReaders++;
      return Future.value();
    }
    final completer = Completer<void>();
    _waitQueue.add(_LockWaiter(isWrite: false, completer: completer));
    return completer.future;
  }

  Future<void> _acquireWrite() {
    if (!_writerActive && _activeReaders == 0 && _waitQueue.isEmpty) {
      _writerActive = true;
      return Future.value();
    }
    final completer = Completer<void>();
    _waitQueue.add(_LockWaiter(isWrite: true, completer: completer));
    return completer.future;
  }

  void _releaseRead() {
    _activeReaders--;
    _dispatchWaiters();
  }

  void _releaseWrite() {
    _writerActive = false;
    _dispatchWaiters();
  }

  void _dispatchWaiters() {
    if (_writerActive || _waitQueue.isEmpty) return;

    final next = _waitQueue.first;
    if (next.isWrite) {
      if (_activeReaders == 0) {
        _waitQueue.removeFirst();
        _writerActive = true;
        next.completer.complete();
      }
      return;
    }

    // Wake up consecutive queued readers until we hit a writer or empty queue.
    while (_waitQueue.isNotEmpty && !_waitQueue.first.isWrite) {
      final reader = _waitQueue.removeFirst();
      _activeReaders++;
      reader.completer.complete();
    }
  }
}

class _LockWaiter {
  final bool isWrite;
  final Completer<void> completer;

  _LockWaiter({required this.isWrite, required this.completer});
}
