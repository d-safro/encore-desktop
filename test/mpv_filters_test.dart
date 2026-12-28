import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_mpv/filters.dart';
import 'package:just_audio_mpv/just_audio_mpv.dart';

import 'package:encore/playback/desktop_audio.dart' show desktopFilters;

import 'support/real_mpv.dart';

/// On the real libmpv. A filter mpv hasn't got is only missed when a song starts, and then the song has no sound at
/// all: that was every song on Windows, whose mpv has the equalizer and little else.
void main() {
  setUpAll(setUpMpv);

  test('mpv says which filters it has, and a made-up one is not among them', () {
    final has = findFilters(const ['equalizer', 'not-a-filter']);
    expect(has, contains('equalizer'));
    expect(has, isNot(contains('not-a-filter')));
  }, skip: noMpv);

  for (final (name, has) in [
    ('the filters this mpv has', null),
    ('only the equalizer, as on Windows', const {'equalizer'}),
    ('no filters at all', const <String>{}),
  ]) {
    test('a song plays with every effect on: $name', () async {
      final here = JustAudioMpv.filtersHere;
      JustAudioMpv.filtersHere = has ?? here;
      addTearDown(() async {
        JustAudioMpv.filtersHere = here;
        await JustAudioMpv.setFilters('');
        await JustAudioMpv.setBoost(0);
      });
      await JustAudioMpv.setFilters(desktopFilters(eq: true, gains: [6, 0, 0, 0, 3], skipSilence: true));
      await JustAudioMpv.setBoost(4.5); // a quiet song, levelled
      final player = newPlayer();
      addTearDown(player.dispose);
      await player.setPitch(1.1);
      await player.setAudioSource(AudioSource.file(toneFile(20).path));
      player.play().ignore();
      expect(await until(() async => player.position > const Duration(seconds: 1)), isTrue, reason: 'it plays');
    }, skip: noMpv);
  }
}
