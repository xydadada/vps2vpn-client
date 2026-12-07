import 'dart:collection';

class _RingBuffer<T> {
  final int maxLength;
  final List<T?> _slots = [];
  int _head = 0;
  int _length = 0;
  int _dropped = 0;

  _RingBuffer(this.maxLength, [List<T>? initial]) {
    if (initial != null && initial.isNotEmpty) {
      final start = initial.length > maxLength ? initial.length - maxLength : 0;
      for (var i = start; i < initial.length; i++) {
        _slots.add(initial[i]);
      }
      _length = _slots.length;
    }
  }

  int get length => _length;

  int get dropped => _dropped;

  void add(T item) {
    if (_length < maxLength) {
      _slots.add(item);
      _length++;
      return;
    }
    _slots[_head] = item;
    _head++;
    if (_head == maxLength) {
      _head = 0;
    }
    _dropped++;
  }

  void addAll(Iterable<T> items) {
    if (items is List<T> && items.length >= maxLength) {
      final start = items.length - maxLength;
      _dropped += _length + start;
      _slots.clear();
      for (var i = start; i < items.length; i++) {
        _slots.add(items[i]);
      }
      _head = 0;
      _length = maxLength;
      return;
    }
    for (final item in items) {
      add(item);
    }
  }

  void clear() {
    _slots.clear();
    _head = 0;
    _length = 0;
    _dropped = 0;
  }

  int _slotOf(int index) {
    if (index < 0 || index >= _length) {
      throw RangeError.index(index, this, 'index', null, _length);
    }
    final slot = _head + index;
    return slot >= maxLength ? slot - maxLength : slot;
  }

  T operator [](int index) => _slots[_slotOf(index)] as T;

  void operator []=(int index, T item) {
    _slots[_slotOf(index)] = item;
  }

  List<T> toUnmodifiableList() {
    if (_length == 0) {
      return List<T>.unmodifiable(const []);
    }
    if (_head == 0) {
      return List<T>.unmodifiable(_slots);
    }
    final ordered = List<T>.filled(
      _length,
      _slots[_head] as T,
      growable: false,
    );
    final firstLen = maxLength - _head;
    for (var i = 0; i < firstLen; i++) {
      ordered[i] = _slots[_head + i] as T;
    }
    for (var i = 0; i < _head; i++) {
      ordered[firstLen + i] = _slots[i] as T;
    }
    return UnmodifiableListView<T>(ordered);
  }

  _RingBuffer<T> clone() {
    final copy = _RingBuffer<T>(maxLength);
    if (_length == 0) {
      return copy;
    }
    if (_head == 0) {
      copy._slots.addAll(_slots);
      copy._length = _length;
      return copy;
    }
    final firstLen = maxLength - _head;
    for (var i = 0; i < firstLen; i++) {
      copy._slots.add(_slots[_head + i]);
    }
    for (var i = 0; i < _head; i++) {
      copy._slots.add(_slots[i]);
    }
    copy._length = _length;
    return copy;
  }
}

class FixedList<T> {
  final int maxLength;
  final _RingBuffer<T> _buf;

  final int _revision;
  List<T>? _snapshot;

  FixedList(this.maxLength, {List<T>? list})
    : assert(maxLength > 0, 'FixedList without a cap grows without bound'),
      _buf = _RingBuffer<T>(maxLength, list),
      _revision = 0;

  FixedList._(this.maxLength, this._buf, this._revision);

  int get revision => _revision;

  int get dropped => _buf.dropped;

  void add(T item) {
    _buf.add(item);
    _snapshot = null;
  }

  void clear() {
    _buf.clear();
    _snapshot = null;
  }

  FixedList<T> append(T item) {
    add(item);
    return FixedList._(maxLength, _buf, _revision + 1);
  }

  FixedList<T> appendAll(Iterable<T> items) {
    _buf.addAll(items);
    _snapshot = null;
    return FixedList._(maxLength, _buf, _revision + 1);
  }

  FixedList<T> replace(Map<int, T> items) {
    items.forEach((index, item) => _buf[index] = item);
    _snapshot = null;
    return FixedList._(maxLength, _buf, _revision + 1);
  }

  List<T> get list => _snapshot ??= _buf.toUnmodifiableList();

  int get length => _buf.length;

  T operator [](int index) => _buf[index];

  T lastOr(T fallback) => _buf.length == 0 ? fallback : _buf[_buf.length - 1];

  FixedList<T> copyWith() {
    return FixedList._(maxLength, _buf.clone(), 0);
  }

  @override
  bool operator ==(Object other) =>
      other is FixedList<T> &&
      identical(other._buf, _buf) &&
      other._revision == _revision;

  @override
  int get hashCode => Object.hash(identityHashCode(_buf), _revision);
}

/// Restores the head that [latest] trimmed off [current] so a paused view
/// stays anchored; the result is capped at [limit] from the tail.
List<T> retainTrimmedHead<T>(
  List<T> current,
  List<T> latest,
  int limit, {
  Object Function(T item)? keyOf,
}) {
  if (current.isEmpty || latest.isEmpty) {
    return latest;
  }
  final first = latest.first;
  final index = keyOf == null
      ? current.indexWhere((item) => identical(item, first))
      : current.indexWhere((item) => keyOf(item) == keyOf(first));
  if (index == 0) {
    return latest;
  }
  final head = index > 0 ? current.sublist(0, index) : current;
  return List.unmodifiable([...head, ...latest].take(limit));
}
