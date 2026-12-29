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

  Future<void> goesOnBefore(Uri next) async {
    var played = Duration.zero;
    final failed = <int?>[];
    final watch = player.positionStream.listen((p) {
      if (player.currentIndex == 0 && p > played) played = p;
    });
    final watch2 = player.errorStream.listen((_) => failed.add(player.currentIndex));
    addTearDown(watch.cancel);
    addTearDown(watch2.cancel);
    await player.setAudioSources([AudioSource.file(toneFile(4).path), AudioSource.uri(next)]);
    player.play().ignore();
    await wait(3000);
    expect(errors, isEmpty);
    expect(player.position, greaterThan(const Duration(seconds: 2)));
    expect(await until(() async => failed.isNotEmpty), isTrue, reason: 'the app hears that the next one failed');
    expect(failed.first, 1);
    expect(played, greaterThan(const Duration(milliseconds: 3400)), reason: 'the first song played to its end');
  }

  test('a song goes on when the server of the next one is gone, and that one then fails by itself', () async {
    final gone = await HttpServer.bind(InternetAddress.loopbackIPv4, 0); // an address nobody listens at
    final next = Uri.parse('http://127.0.0.1:${gone.port}/next');
    await gone.close();
    await goesOnBefore(next);
  }, skip: noMpv);

  test('a song goes on when the file of the next one is gone, and that one then fails by itself', () async {
    await goesOnBefore(Uri.file('${toneFile(1).parent.path}/gone.flac'));
  }, skip: noMpv);

  test('a song that can\'t be opened still fails', () async {
    final gone = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final song = Uri.parse('http://127.0.0.1:${gone.port}/song?id=a b&t=%2F.');
    await gone.close();
    await expectLater(player.setAudioSource(AudioSource.uri(song)), throwsA(isA<PlayerException>()));
    final dir = Directory.systemTemp.createTempSync("encore's (1) 100% é");
    addTearDown(() => dir.deleteSync(recursive: true));
    await expectLater(player.setAudioSource(AudioSource.file('${dir.path}/not there.flac')), throwsA(isA<PlayerException>()));
    final text = File('${dir.path}/a text.flac')..writeAsStringSync('this is no song');
    await expectLater(player.setAudioSource(AudioSource.file(text.path)), throwsA(isA<PlayerException>()));
  }, skip: noMpv);
}
