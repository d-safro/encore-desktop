// Encore's own players on the real libmpv, with the sound going nowhere. A computer without libmpv skips these
// tests (noMpv); `sudo apt install libmpv2` or mpv-libs brings it.
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_mpv/just_audio_mpv.dart';

/// Why these tests can't run here, or null when they can.
final String? noMpv = () {
  for (final name in [?Platform.environment['LIBMPV_LIBRARY_PATH'], 'libmpv.so', 'libmpv.so.2']) {
    try {
      DynamicLibrary.open(name);
      return null;
    } catch (_) {}
  }
  return 'no libmpv on this computer';
}();

/// Once per test file (setUpAll).
Future<void> setUpMpv() async {
  if (noMpv != null) return;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // real connections (to servers in the test itself)
  await JustAudioMpv.setDevice('null'); // plays in real time, to nowhere
  JustAudioMpv.ensureInitialized();
}

AudioPlayer newPlayer() => AudioPlayer(handleAudioSessionActivation: false, handleInterruptions: false);

/// A tone as a WAV file (16 bit, as FLAC and CDs are), [seconds] long, at half of full scale.
Uint8List tone(int seconds, {int rate = 8000}) {
  final samples = rate * seconds, bytes = ByteData(44 + samples * 2);
  void text(int at, String s) => [for (var i = 0; i < 4; i++) bytes.setUint8(at + i, s.codeUnitAt(i))];
  text(0, 'RIFF');
  bytes.setUint32(4, 36 + samples * 2, Endian.little);
  text(8, 'WAVE');
  text(12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little);
  bytes.setUint16(22, 1, Endian.little);
  bytes.setUint32(24, rate, Endian.little);
  bytes.setUint32(28, rate * 2, Endian.little);
  bytes.setUint16(32, 2, Endian.little);
  bytes.setUint16(34, 16, Endian.little);
  text(36, 'data');
  bytes.setUint32(40, samples * 2, Endian.little);
  for (var i = 0; i < samples; i++) {
    bytes.setInt16(44 + i * 2, (sin(2 * pi * 440 * i / rate) * 16384).round(), Endian.little);
  }
  return bytes.buffer.asUint8List();
}

File toneFile(int seconds) {
  final dir = Directory.systemTemp.createTempSync('encore-tone');
  addTearDown(() => dir.deleteSync(recursive: true));
  return File('${dir.path}/tone.wav')..writeAsBytesSync(tone(seconds));
}

Future<void> wait(int ms) => Future.delayed(Duration(milliseconds: ms));

/// Waits (at most ten seconds) for [ok].
Future<bool> until(Future<bool> Function() ok) async {
  for (var i = 0; i < 200; i++) {
    if (await ok()) return true;
    await wait(50);
  }
  return false;
}
