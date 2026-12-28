// Where Encore looks for a PipeWire sound server. Without one, mpv must not try PipeWire: it can hang for ever
// (packages/just_audio_mpv/lib/pipewire.dart).
@TestOn('linux')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_mpv/pipewire.dart';

import 'support/real_mpv.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('encore-pipewire'));
  tearDown(() => dir.deleteSync(recursive: true));

  bool here(Map<String, String> environment) => pipeWireHere(environment, systemDir: '${dir.path}/system');
  Future<void> server(String path) async {
    File(path).parent.createSync(recursive: true);
    final s = await ServerSocket.bind(InternetAddress(path, type: InternetAddressType.unix), 0);
    addTearDown(s.close);
  }

  test('no server: neither in the runtime folder nor for the whole system', () {
    expect(here({'XDG_RUNTIME_DIR': dir.path}), isFalse);
    expect(here({}), isFalse);
  });

  test('a server in the runtime folder, or in the one set for PipeWire alone', () async {
    await server('${dir.path}/pipewire-0');
    expect(here({'XDG_RUNTIME_DIR': dir.path}), isTrue);
    expect(here({'PIPEWIRE_RUNTIME_DIR': dir.path, 'XDG_RUNTIME_DIR': '/nowhere'}), isTrue);
    expect(here({'PIPEWIRE_RUNTIME_DIR': '/nowhere', 'XDG_RUNTIME_DIR': dir.path}), isFalse);
  });

  test('a server for the whole system', () async {
    await server('${dir.path}/system/pipewire-0');
    expect(here({'XDG_RUNTIME_DIR': '/nowhere'}), isTrue);
  });

  test('a server that PIPEWIRE_REMOTE names', () async {
    await server('${dir.path}/mine');
    expect(here({'XDG_RUNTIME_DIR': dir.path, 'PIPEWIRE_REMOTE': 'mine'}), isTrue);
    expect(here({'PIPEWIRE_REMOTE': '${dir.path}/mine'}), isTrue);
    expect(here({'XDG_RUNTIME_DIR': dir.path, 'PIPEWIRE_REMOTE': 'other'}), isFalse);
    expect(here({'XDG_RUNTIME_DIR': dir.path, 'PIPEWIRE_REMOTE': ''}), isFalse);
    expect(here({'PIPEWIRE_REMOTE': '[ "a" "b" ]'}), isTrue); // not looked into
  });

  test('the players are kept from PipeWire when there is no server, and only then', () async {
    await setUpMpv();
    final getenv = DynamicLibrary.process()
        .lookupFunction<Pointer<Utf8> Function(Pointer<Utf8>), Pointer<Utf8> Function(Pointer<Utf8>)>('getenv');
    final value = using((a) => getenv('SPA_PLUGIN_DIR'.toNativeUtf8(allocator: a)));
    final plugins = value == nullptr ? null : value.toDartString();
    expect(plugins, pipeWireHere(Platform.environment) ? isNot('/nonexistent') : '/nonexistent');
  }, skip: noMpv);
}
