import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// One running process: its image name (lower case), id and parent's id.
typedef VpsProcess = ({String image, int pid, int parent});

const _th32csSnapProcess = 0x00000002;
const _maxPath = 260;

final class _ProcessEntry32W extends Struct {
  @Uint32()
  external int dwSize;
  @Uint32()
  external int cntUsage;
  @Uint32()
  external int th32ProcessID;
  @IntPtr()
  external int th32DefaultHeapID;
  @Uint32()
  external int th32ModuleID;
  @Uint32()
  external int cntThreads;
  @Uint32()
  external int th32ParentProcessID;
  @Int32()
  external int pcPriClassBase;
  @Uint32()
  external int dwFlags;
  @Array(_maxPath)
  external Array<Uint16> szExeFile;
}

typedef _SnapshotNative = Pointer<Void> Function(Uint32, Uint32);
typedef _Snapshot = Pointer<Void> Function(int, int);
typedef _WalkNative = Int32 Function(Pointer<Void>, Pointer<_ProcessEntry32W>);
typedef _Walk = int Function(Pointer<Void>, Pointer<_ProcessEntry32W>);
typedef _CloseNative = Int32 Function(Pointer<Void>);
typedef _Close = int Function(Pointer<Void>);

class _Toolhelp {
  _Toolhelp(DynamicLibrary k)
    : snapshot = k.lookupFunction<_SnapshotNative, _Snapshot>(
        'CreateToolhelp32Snapshot',
      ),
      first = k.lookupFunction<_WalkNative, _Walk>('Process32FirstW'),
      next = k.lookupFunction<_WalkNative, _Walk>('Process32NextW'),
      close = k.lookupFunction<_CloseNative, _Close>('CloseHandle');

  final _Snapshot snapshot;
  final _Walk first;
  final _Walk next;
  final _Close close;
}

_Toolhelp? _toolhelp;

/// Every process with its parent, read in-process instead of starting
/// tasklist.exe and PowerShell; null off Windows or when the snapshot fails.
List<VpsProcess>? vpsListProcesses() {
  if (!Platform.isWindows) return null;
  try {
    final api = _toolhelp ??= _Toolhelp(DynamicLibrary.open('kernel32.dll'));
    final snap = api.snapshot(_th32csSnapProcess, 0);
    if (snap.address == -1 || snap.address == 0) return null;
    final entry = calloc<_ProcessEntry32W>();
    try {
      entry.ref.dwSize = sizeOf<_ProcessEntry32W>();
      final all = <VpsProcess>[];
      var ok = api.first(snap, entry);
      while (ok != 0) {
        final e = entry.ref;
        all.add((
          image: _exeName(e.szExeFile).toLowerCase(),
          pid: e.th32ProcessID,
          parent: e.th32ParentProcessID,
        ));
        ok = api.next(snap, entry);
      }
      return all.isEmpty ? null : all;
    } finally {
      calloc.free(entry);
      api.close(snap);
    }
  } catch (_) {
    return null;
  }
}

String _exeName(Array<Uint16> chars) {
  final units = <int>[];
  for (var i = 0; i < _maxPath; i++) {
    final c = chars[i];
    if (c == 0) break;
    units.add(c);
  }
  return String.fromCharCodes(units);
}

const _hkeyCurrentUser = 0x80000001;
const _rrfRtAny = 0x0000ffff;
const _errorFileNotFound = 2;
const _errorMoreData = 234;
const _regSz = 1;
const _regExpandSz = 2;
const _regBinary = 3;
const _regDword = 4;

typedef _RegGetValueNative =
    Int32 Function(
      IntPtr,
      Pointer<Utf16>,
      Pointer<Utf16>,
      Uint32,
      Pointer<Uint32>,
      Pointer<Uint8>,
      Pointer<Uint32>,
    );
typedef _RegGetValue =
    int Function(
      int,
      Pointer<Utf16>,
      Pointer<Utf16>,
      int,
      Pointer<Uint32>,
      Pointer<Uint8>,
      Pointer<Uint32>,
    );

_RegGetValue? _regGetValue;

/// [names] under HKCU\[subkey], printed as `reg query` prints them, so the
/// same parsers read either; null when a read fails for another reason than
/// a missing value, and the caller runs reg.exe instead.
String? vpsRegQuery(String subkey, List<String> names) {
  if (!Platform.isWindows) return null;
  try {
    final get = _regGetValue ??= DynamicLibrary.open(
      'advapi32.dll',
    ).lookupFunction<_RegGetValueNative, _RegGetValue>('RegGetValueW');
    final out = StringBuffer();
    final ok = using((arena) {
      final key = subkey.toNativeUtf16(allocator: arena);
      final type = arena<Uint32>();
      final size = arena<Uint32>();
      for (final name in names) {
        final value = name.toNativeUtf16(allocator: arena);
        size.value = 0;
        var status = get(
          _hkeyCurrentUser,
          key,
          value,
          _rrfRtAny,
          type,
          nullptr,
          size,
        );
        if (status == _errorFileNotFound) continue;
        if (status != 0 && status != _errorMoreData) return false;
        final data = arena<Uint8>(size.value + 2);
        status = get(_hkeyCurrentUser, key, value, _rrfRtAny, type, data, size);
        if (status == _errorFileNotFound) continue;
        if (status != 0) return false;
        final bytes = data.asTypedList(size.value);
        final text = switch (type.value) {
          _regDword when bytes.length >= 4 => (
            'REG_DWORD',
            '0x${(bytes[0] | bytes[1] << 8 | bytes[2] << 16 | bytes[3] << 24).toRadixString(16)}',
          ),
          _regSz || _regExpandSz => (
            type.value == _regSz ? 'REG_SZ' : 'REG_EXPAND_SZ',
            _utf16(bytes),
          ),
          _regBinary => (
            'REG_BINARY',
            [
              for (final b in bytes)
                b.toRadixString(16).padLeft(2, '0').toUpperCase(),
            ].join(),
          ),
          _ => null,
        };
        if (text == null) continue;
        out.writeln('    $name    ${text.$1}    ${text.$2}');
      }
      return true;
    });
    return ok ? out.toString() : null;
  } catch (_) {
    return null;
  }
}

String _utf16(List<int> bytes) {
  final units = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    final unit = bytes[i] | bytes[i + 1] << 8;
    if (unit == 0) break;
    units.add(unit);
  }
  return String.fromCharCodes(units);
}
