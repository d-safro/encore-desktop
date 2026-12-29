import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

import 'support/real_mpv.dart';

/// A place in a song mpv hasn't opened yet: a queue restored at start-up, and the playing song set up again when the
/// way to the server changes (the home address and back). It started again from 0:00.
void main() {
  setUpAll(setUpMpv);

  late AudioPlayer player;
  final at = const Duration(seconds: 20);
  // (paused, mpv can say it's a fraction of a second earlier)
  Matcher there([int more = 5]) =>
      allOf(greaterThan(at - const Duration(seconds: 1)), lessThan(at + Duration(seconds: more)));

  Future<void> twoSongs({int seconds = 40}) async {
    player = newPlayer();
    addTearDown(player.dispose);
    await player.setAudioSources([for (var i = 0; i < 2; i++) AudioSource.file(toneFile(seconds + i).path)]);
  }

  Future<void> playing() async {
    player.play().ignore();
    expect(await until(() async => player.position > const Duration(milliseconds: 500)), isTrue, reason: 'it plays');
  }

  test('a place in another song of the queue', () async {
    await twoSongs();
    await playing();
    await player.seek(at, index: 1);
    await wait(1500);
    expect(player.currentIndex, 1);
    expect(player.position, there());
    // and in the song that's open already
    await player.seek(const Duration(seconds: 5), index: 1);
    await wait(500);
    expect(player.position, lessThan(const Duration(seconds: 8)));
  }, skip: noMpv);

  test('a place in a song sought as its turn comes (an episode goes on where you stopped)', () async {
    player = newPlayer();
    addTearDown(player.dispose);
    await player.setAudioSources([AudioSource.file(toneFile(3).path), AudioSource.file(toneFile(41).path)]);
    final watch = player.currentIndexStream.distinct().listen((i) {
      if (i == 1) player.seek(at); // mpv is only opening it
    });
    addTearDown(watch.cancel);
    await playing();
    expect(await until(() async => player.currentIndex == 1 && player.position > at), isTrue);
    await wait(1000);
    expect(player.position, there());
  }, skip: noMpv);

  for (final paused in [false, true]) {
    test('the ${paused ? 'paused' : 'playing'} song set up again carries on from where it was', () async {
      await twoSongs();
      await playing();
      await player.seek(at);
      await wait(500);
      if (paused) await player.pause();
      final again = AudioSource.file(toneFile(40).path);
      await player.removeAudioSourceAt(0);
      await player.insertAudioSource(0, again);
      await player.seek(at, index: 0);
      await wait(1000);
      expect(player.currentIndex, 0);
      expect(player.position, there());
      if (paused) player.play().ignore();
      await wait(1000);
      expect(player.position, there(8), reason: 'and plays on from there');
      expect(player.playing, isTrue);
    }, skip: noMpv);
  }

  test('a restored queue shows its place from the start, not 0:00 for a moment (which would be kept)', () async {
    player = newPlayer();
    addTearDown(player.dispose);
    final seen = <Duration>[];
    final loading = player.setAudioSources([
      for (var i = 0; i < 2; i++) AudioSource.file(toneFile(40 + i).path),
    ], initialIndex: 1, initialPosition: at);
    final watch = player.playbackEventStream
        .where((e) => e.processingState != ProcessingState.idle)
        .listen((e) => seen.add(e.updatePosition));
    addTearDown(watch.cancel);
    await loading;
    await wait(500);
    expect(seen.skip(1), everyElement(at)); // (the first is just_audio's own, before mpv is asked)
    await playing();
    expect(player.position, there());
  }, skip: noMpv);

  test('the song after the one that started in the middle starts at 0:00', () async {
    await twoSongs(seconds: 21);
    await playing();
    await player.seek(at, index: 0);
    expect(await until(() async => player.currentIndex == 1), isTrue);
    await wait(500);
    expect(player.position, lessThan(const Duration(seconds: 3)));
  }, skip: noMpv);

  test('the last song picked again after the queue ended is playing, not over, and ends again', () async {
    await twoSongs(seconds: 2);
    final states = <ProcessingState>[];
    final watch = player.processingStateStream.listen((s) {
      states.add(s);
      if (s == ProcessingState.completed) player.pause(); // as the app does
    });
    addTearDown(watch.cancel);
    Future<bool> ended() => until(() async => player.processingState == ProcessingState.completed && !player.playing);
    await player.seek(Duration.zero, index: 1);
    player.play().ignore();
    expect(await ended(), isTrue);
    await player.seek(Duration.zero, index: 1);
    player.play().ignore();
    expect(await until(() async => player.position > const Duration(seconds: 1)), isTrue);
    expect(player.processingState, ProcessingState.ready);
    expect(await ended(), isTrue, reason: 'the app hears of the end again (the next songs, sleep after this song)');
    expect(states.where((s) => s == ProcessingState.completed), hasLength(2));
  }, skip: noMpv);

  test('dragging back into the last song after the queue ended, then Play: it is playing, not over', () async {
    await twoSongs(seconds: 4);
    final watch = player.processingStateStream.listen((s) {
      if (s == ProcessingState.completed) player.pause(); // as the app does
    });
    addTearDown(watch.cancel);
    Future<bool> ended() => until(() async => player.processingState == ProcessingState.completed && !player.playing);
    await player.seek(const Duration(seconds: 3), index: 1);
    player.play().ignore();
    expect(await ended(), isTrue);
    await player.seek(const Duration(seconds: 1)); // (no index: the seek bar)
    player.play().ignore();
    expect(await until(() async => player.position > const Duration(seconds: 2)), isTrue);
    expect((player.currentIndex, player.processingState), (1, ProcessingState.ready));
    expect(await ended(), isTrue);
  }, skip: noMpv);

  test('a stream that can only be played from its start is played from there, not skipped', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((r) async {
      r.response.headers.contentType = ContentType('audio', 'wav');
      r.response.add(tone(60)); // no length, no ranges
      await r.response.close().catchError((_) {});
    });
    player = newPlayer();
    addTearDown(player.dispose);
    final errors = <Object>[];
    final watch = player.errorStream.listen(errors.add);
    addTearDown(watch.cancel);
    await player.setAudioSource(AudioSource.uri(Uri.parse('http://127.0.0.1:${server.port}/song')), initialPosition: at);
    await playing();
    expect(errors, isEmpty);
  }, skip: noMpv);
}
