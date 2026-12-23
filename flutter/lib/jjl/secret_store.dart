// Keeps this PC's hub token encrypted for the current Windows user (DPAPI).
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

final class _Blob extends Struct {
  @Uint32()
  external int size;
  external Pointer<Uint8> data;
}

typedef _CryptC = Int32 Function(Pointer<_Blob>, Pointer<Void>, Pointer<_Blob>, Pointer<Void>,
    Pointer<Void>, Uint32, Pointer<_Blob>);
typedef _CryptDart = int Function(Pointer<_Blob>, Pointer<Void>, Pointer<_Blob>, Pointer<Void>,
    Pointer<Void>, int, Pointer<_Blob>);

Uint8List _dpapi(String function, List<int> input) {
  final crypt = DynamicLibrary.open('crypt32.dll').lookupFunction<_CryptC, _CryptDart>(function);
  final localFree = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<Pointer Function(Pointer), Pointer Function(Pointer)>('LocalFree');
  return using((arena) {
    final data = arena<Uint8>(input.length);
    data.asTypedList(input.length).setAll(0, input);
    final from = arena<_Blob>();
    from.ref
      ..size = input.length
      ..data = data;
    final to = arena<_Blob>();
    const noPrompt = 1;
    if (crypt(from, nullptr, nullptr, nullptr, nullptr, noPrompt, to) == 0) {
      throw const FileSystemException('DPAPI failed');
    }
    final result = Uint8List.fromList(to.ref.data.asTypedList(to.ref.size));
    localFree(to.ref.data);
    return result;
  });
}

class SecretStore {
  File get _file =>
      File('${Platform.environment['APPDATA']}\\JJL Remote Support\\jjl-support.dat');

  Map<String, dynamic>? load() {
    try {
      return jsonDecode(utf8.decode(_dpapi('CryptUnprotectData', _file.readAsBytesSync())));
    } catch (_) {
      return null; // not set up yet, or set up under another Windows account
    }
  }

  void save(Map<String, String> value) {
    _file.parent.createSync(recursive: true);
    _file.writeAsBytesSync(_dpapi('CryptProtectData', utf8.encode(jsonEncode(value))), flush: true);
  }
}
