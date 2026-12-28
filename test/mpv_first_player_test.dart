import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_mpv/just_audio_mpv.dart';

import 'support/real_mpv.dart';

/// just_audio clears out old players right before it makes the first one, without waiting for it: the first player
/// of each start mustn't go with them (it could then no longer be stopped, measured or have its sound changed).
void main() {
  setUpAll(setUpMpv);

  test('the first player is reached by the app, and stops when told', () async {
    final player = newPlayer();
    addTearDown(player.dispose);
    await player.setAudioSource(AudioSource.file(toneFile(30).path));
    player.play().ignore();
    expect(await until(() async => player.position > const Duration(milliseconds: 500)), isTrue, reason: 'it plays');
    expect(JustAudioMpv.devices, isNotEmpty, reason: 'the outputs to choose from');

    // the sound wave (if this mpv can measure), and a filter change while it plays
    final canMeasure = JustAudioMpv.has('astats');
    if (canMeasure) {
      expect(await until(() async => await JustAudioMpv.level() != null), isTrue, reason: 'the wave gets its reading');
      final before = (await JustAudioMpv.level())!.$1;
      await JustAudioMpv.setBoost(-20);
      addTearDown(() => JustAudioMpv.setBoost(0));
      expect(
        await until(() async => ((await JustAudioMpv.level())?.$1 ?? 0) < before - 15),
        isTrue,
        reason: 'a change of the sound is heard at once',
      );
    }

    await player.stop();
    expect(JustAudioMpv.devices, isEmpty, reason: 'the player was found and closed, not left playing on its own');
  }, skip: noMpv);
}
