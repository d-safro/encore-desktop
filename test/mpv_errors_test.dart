import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

import 'support/real_mpv.dart';

/// What mpv complains about, and when that means a song can't be played.
void main() {
  setUpAll(setUpMpv);

  late AudioPlayer player;
  final errors = <Object>[];
  setUp(() {
    errors.clear();
    if (noMpv != null) return;
    player = newPlayer();
    addTearDown(player.dispose);
    final watch = player.errorStream.listen(errors.add);
    addTearDown(watch.cancel);
  });

  test('a song the server needs seven seconds to find plays', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((r) async {
      await wait(7000);
      r.response.headers.contentType = ContentType('audio', 'wav');
      r.response.add(tone(20));
      await r.response.close().catchError((_) {});
    });
    await player.setAudioSource(AudioSource.uri(Uri.parse('http://127.0.0.1:${server.port}/song')));
    player.play().ignore();
    expect(await until(() async => player.position > const Duration(seconds: 1)), isTrue);
    expect(errors, isEmpty);
  }, skip: noMpv);
}
