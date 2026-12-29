import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_mpv/just_audio_mpv.dart';

import 'support/real_mpv.dart';

// An output device chosen in Encore that the computer no longer has (Bluetooth headphones off, a cable out).

/// A computer with no sound (the one these tests run on, often) gets a default device that takes it all: ALSA's "null".
void _aDefaultThatOpens() {
  final dir = Directory.systemTemp.createTempSync('encore-alsa');
  addTearDown(() => dir.deleteSync(recursive: true));
  final conf = File('${dir.path}/asound.conf')..writeAsStringSync('pcm.!default { type null }\n');
  final setenv = DynamicLibrary.process()
      .lookupFunction<Int Function(Pointer<Utf8>, Pointer<Utf8>, Int), int Function(Pointer<Utf8>, Pointer<Utf8>, int)>('setenv');
  using((a) => setenv('ALSA_CONFIG_PATH'.toNativeUtf8(allocator: a), conf.path.toNativeUtf8(allocator: a), 1));
}

void main() {
  setUpAll(setUpMpv);

  test('songs play on the system\'s default while the chosen device is missing', () async {
    _aDefaultThatOpens();
    await JustAudioMpv.setMasterVolume(0); // (on a computer with sound)
    await JustAudioMpv.setDevice('alsa/headphones-that-are-off');
    addTearDown(() => JustAudioMpv.setDevice('null'));
    final p = newPlayer();
    addTearDown(p.dispose);
    final errors = <Object>[];
    p.errorStream.listen(errors.add);
    await p.setAudioSource(AudioSource.uri(toneFile(30).uri));
    p.play().ignore();
    expect(await until(() async => p.position > const Duration(milliseconds: 500)), isTrue, reason: '$errors');
    expect(errors, isEmpty);
    expect(JustAudioMpv.deviceNow, 'auto');
    expect(JustAudioMpv.device, 'alsa/headphones-that-are-off', reason: 'it is used again once it is back');
  }, skip: noMpv);
}
