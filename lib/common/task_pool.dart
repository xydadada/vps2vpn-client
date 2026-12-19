import 'dart:async';
import 'dart:collection';

class TaskPool {
  TaskPool(this.concurrency) : assert(concurrency > 0);

  final int concurrency;

  final _waiting = SplayTreeMap<int, Queue<Completer<void>>>();
  int _pending = 0;
  int _active = 0;

  int get activeCount => _active;

  int get pendingCount => _pending;

  int get idleSlots => _waiting.isEmpty ? concurrency - _active : 0;

  Future<T> run<T>(Future<T> Function() task, {int priority = 0}) async {
    if (_active >= concurrency || _waiting.isNotEmpty) {
      final waiter = Completer<void>();
      _waiting.putIfAbsent(priority, Queue.new).add(waiter);
      _pending++;
      await waiter.future;
    } else {
      _active++;
    }
    try {
      return await task();
    } finally {
      if (_waiting.isNotEmpty) {
        final next = _waiting.lastKey()!;
        final queue = _waiting[next]!;
        queue.removeFirst().complete();
        _pending--;
        if (queue.isEmpty) _waiting.remove(next);
      } else {
        _active--;
      }
    }
  }
}
