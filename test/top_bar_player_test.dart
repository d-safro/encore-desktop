// The window's top bar (the search box in the middle of the pane, the notifications bell at its right end), and
// the full-screen player laid out for a window: cover and controls side by side in the middle, the skip buttons in
// the row with the others, the song's sound wave over the seek bar.
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/desktop.dart' show minWindowSize;
import 'package:encore/desktop/desktop_settings.dart' show DesktopSettings;
import 'package:encore/desktop/host.dart' show MpvSound;
import 'package:encore/desktop/notifications.dart';
import 'package:encore/desktop/shell.dart';
import 'package:encore/playback/desktop_audio.dart' show soundWave, setSoundWave;
import 'package:encore_core/core/settings.dart' show prefs;
import 'package:encore_core/data/follows.dart' show Release;
import 'package:encore_core/data/models.dart' show PodcastEpisode;
import 'package:encore_core/ui/actions.dart' show toast;
import 'package:encore_core/ui/screens/player.dart';
import 'package:encore_core/ui/screens/podcasts.dart' show PodcastScreen;
import 'package:encore_core/ui/sound_wave.dart';
import 'package:just_audio_mpv/just_audio_mpv.dart' as mpv;

import 'support/ui_rig.dart';

Finder _tip(String starts) => find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').startsWith(starts));
Finder get _searchBox => find.byWidgetPredicate((w) => w is TextField && w.focusNode == desktopSearchFocus);
Finder _inPlayer(Finder f) => find.descendant(of: find.byType(PlayerScreen), matching: f);

void main() {
  setUpAll(setUpRig);
  // the pretend server's releases and episodes are from the middle of November 2026
  setUp(() => noticesNow = () => DateTime(2026, 11, 25, 12));
  tearDown(() => noticesNow = DateTime.now);

  group('what the bell lists', () {
    final now = DateTime(2026, 11, 25, 12);
    Release release(String title, String date, {String type = 'album'}) =>
        Release(artistId: 'ar1', artist: 'Marisol Vega', title: title, date: date, type: type, ownId: 'al9');
    PodcastEpisode episode(String id, DateTime? published, {bool played = false, String channel = 'pc0'}) =>
        PodcastEpisode(id: id, channelId: channel, title: 'Episode $id', show: 'Liner Notes', published: published, played: played);

    test('releases that are out, and episodes not yet played, newest first', () {
      final list = noticesFrom(
        releases: [release('Paper Houses', '2026-11-10'), release('Lumen', '2026-11-24', type: 'single')],
        episodes: [episode('e1', DateTime(2026, 11, 20)), episode('e2', DateTime(2026, 11, 1))],
        now: now,
      );
      expect([for (final n in list) n.body], ['Lumen · Single', 'Episode e1', 'Paper Houses · Album', 'Episode e2']);
      expect(list.first.title, 'New from Marisol Vega');
      expect(list.first.route, '/album/al9');
      expect(list[1].title, 'Liner Notes');
      expect(list[1].route, '/podcast/pc0');
      expect(list[1].episode, isTrue);
    });
    test('not what is only announced, long past, already played, or without a show to open', () {
      final list = noticesFrom(
        releases: [release('Next year', '2027-01-15'), release('Old', '2026-08-01'), release('No day', '')],
        episodes: [
          episode('played', DateTime(2026, 11, 20), played: true),
          episode('old', DateTime(2026, 9, 1)),
          episode('undated', null),
          episode('orphan', DateTime(2026, 11, 20), channel: ''),
        ],
        now: now,
      );
      expect(list, isEmpty);
    });
    test('never more than the list holds', () {
      final list = noticesFrom(
        releases: const [],
        episodes: [for (var i = 0; i < 80; i++) episode('e$i', DateTime(2026, 11, 20, 0, i))],
        now: now,
      );
      expect(list, hasLength(noticesKept));
      expect(list.first.key, 'episode:e79');
    });
    test('says how long ago in days, then weeks', () {
      expect(noticeAge(DateTime(2026, 11, 25, 1), now), 'Today');
      expect(noticeAge(DateTime(2026, 11, 24, 23), now), 'Yesterday');
      expect(noticeAge(DateTime(2026, 11, 20), now), '5 days ago');
      expect(noticeAge(DateTime(2026, 11, 4), now), '3 weeks ago');
    });
  });

  group('the top bar', () {
    for (final width in [minWindowSize.width, 1000.0, 1280.0, 1700.0]) {
      testWidgets('at $width wide: the search box in the middle, the bell at the right end', (t) async {
        await pumpDesktop(t, '/home', size: Size(width, 800));
        expect(t.takeException(), isNull);
        final left = t.getRect(_tip('Back (Alt')).left, right = t.getRect(_tip('Notifications')).right;
        final box = t.getRect(_searchBox);
        // (the bar's own padding is 8 on the left and 12 on the right)
        expect(box.center.dx, closeTo((left + right) / 2, 3));
        expect(box.width, lessThanOrEqualTo(460));
        expect(box.left, greaterThan(t.getRect(_tip('Forward (Alt')).right - 1));
        expect(box.right, lessThan(t.getRect(_tip('Notifications')).left + 1));
      });
    }

    testWidgets('the bell counts what you have not seen, lists it, and remembers once it was opened', (t) async {
      await pumpDesktop(t, '/home');
      // three releases and six episodes from the pretend server
      expect(_tip('Notifications · 9 new'), findsOneWidget);
      expect(find.text('Nothing new'), findsNothing);

      await t.tap(_tip('Notifications'));
      await settle(t);
      expect(find.text('New from Artist 0'), findsOneWidget);
      expect(find.text('Release 2 · Album'), findsOneWidget);
      expect(find.textContaining('Episode 120'), findsWidgets);
      final dots = find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'New');
      expect(dots, findsWidgets, reason: 'a dot on each line that is new');
      expect(prefs.getStringList('noticesSeen'), hasLength(9));

      // closed (Escape) and looked at again: nothing is new any more
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t);
      expect(_tip('Notifications · '), findsNothing);
      expect(_tip('Notifications'), findsOneWidget);
      await t.tap(_tip('Notifications'));
      await settle(t);
      expect(find.text('New from Artist 0'), findsOneWidget, reason: 'still listed');
      expect(dots, findsNothing, reason: 'but no longer new');
    });

    testWidgets('a line opens what it is about', (t) async {
      await pumpDesktop(t, '/home');
      await t.tap(_tip('Notifications'));
      await settle(t);
      await t.tap(find.descendant(of: find.byType(MenuAnchor), matching: find.textContaining('Episode 120')).last);
      await settle(t);
      expect(find.byType(PodcastScreen), findsOneWidget);
      expect(find.text('Notifications'), findsNothing, reason: 'the list closed');
    });

    testWidgets('with nothing to tell: no number, and the list says so', (t) async {
      noticesNow = () => DateTime(2027, 6, 1); // months later: all of it is old
      await pumpDesktop(t, '/home');
      expect(_tip('Notifications · '), findsNothing);
      await t.tap(_tip('Notifications'));
      await settle(t);
      expect(find.text('Nothing new'), findsOneWidget);
    });
  });

  group('typing in the search box on another page', () {
    testWidgets('opens the Search page, and the box keeps the keyboard', (t) async {
      final router = await pumpDesktop(t, '/home');
      await t.tap(_searchBox);
      await t.pump();
      // one letter: the page opens, and must not take the keyboard for a single frame (the next letters were lost)
      await t.enterText(_searchBox, 'm');
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(desktopSearchFocus.hasPrimaryFocus, isTrue, reason: 'frame $i');
      }
      expect(router.state.uri.toString(), '/search');
      t.testTextInput.enterText('marisol');
      await t.pump(const Duration(milliseconds: 600));
      await settle(t);
      expect(desktopSearchFocus.hasPrimaryFocus, isTrue);
      expect(t.widget<TextField>(_searchBox).controller!.text, 'marisol');
      expect(find.text('Search your library'), findsNothing); // results, not the empty page
      expect(t.takeException(), isNull);
    });

    testWidgets('and coming back to Search with words in the box shows their results', (t) async {
      final router = await pumpDesktop(t, '/home');
      await t.enterText(_searchBox, 'marisol');
      await t.pump(const Duration(milliseconds: 600));
      await settle(t);
      router.go('/radio');
      await settle(t);
      router.go('/search');
      await t.pump(const Duration(milliseconds: 600));
      await settle(t);
      expect(find.text('Search your library'), findsNothing);
    });
  });

  testWidgets('a message shows above the player bar, not over its controls', (t) async {
    await pumpDesktop(t, '/home');
    toast(t.element(_searchBox), 'Added to queue');
    await settle(t);
    final message = t.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);
    expect(message.bottom, lessThanOrEqualTo(t.getRect(find.byType(PlayerBar)).top));
  });

  group('the full-screen player in a window', () {
    for (final size in [minWindowSize, const Size(900, 600), const Size(1280, 800), const Size(2200, 1000)]) {
      testWidgets('fits at ${size.width.round()}×${size.height.round()}', (t) async {
        await pumpDesktop(t, '/player', size: size);
        expect(t.takeException(), isNull);
        expect(find.byType(PlayerScreen), findsOneWidget);
        // the controls' column: never wider than its limit, never narrower than its seven buttons
        final row = t.getRect(_inPlayer(_tip('Previous'))).left;
        final end = t.getRect(_inPlayer(_tip('Repeat'))).right;
        expect(end - row, lessThanOrEqualTo(playerControlsWidth));
        expect(end, lessThanOrEqualTo(size.width));
        // cover and controls stay together in the middle of a very wide window
        final cover = t.getRect(_inPlayer(find.byType(Hero)).first);
        expect(cover.left, greaterThanOrEqualTo((size.width - playerDesktopWidth) / 2 - 1));
        expect(end, lessThanOrEqualTo((size.width + playerDesktopWidth) / 2 + 1));
        expect(cover.right, lessThan(row));
      });
    }

    testWidgets('skip back and forward sit beside play, in the row with the other buttons', (t) async {
      await pumpDesktop(t, '/player');
      final back = t.getRect(_inPlayer(find.byKey(const ValueKey('skip-back'))));
      final forward = t.getRect(_inPlayer(find.byKey(const ValueKey('skip-forward'))));
      final previous = t.getRect(_inPlayer(_tip('Previous'))), next = t.getRect(_inPlayer(_tip('Next')));
      expect(back.center.dy, closeTo(previous.center.dy, 1));
      expect(forward.center.dy, closeTo(next.center.dy, 1));
      expect(back.left, greaterThanOrEqualTo(previous.right - 1));
      expect(forward.right, lessThanOrEqualTo(next.left + 1));
      expect(_inPlayer(find.byKey(const ValueKey('skip-back'))), findsOneWidget, reason: 'not between the times too');
    });

    testWidgets('the sound wave is over the seek bar, as wide as it', (t) async {
      await pumpDesktop(t, '/player');
      final wave = t.getRect(_inPlayer(find.byType(SoundWave)));
      final seek = t.getRect(_inPlayer(find.byType(Slider)));
      expect(wave.height, greaterThan(40));
      expect(wave.bottom, lessThanOrEqualTo(seek.top + 1));
      expect(wave.left, closeTo(seek.left, 16));
      expect(wave.right, closeTo(seek.right, 16));
    });

    testWidgets('switched off in Settings › Desktop: no wave, and the sound is not measured', (t) async {
      await pumpDesktop(t, '/player', extraPrefs: {'soundWave': false});
      expect(soundWave, isFalse);
      expect(const MpvSound().measuresLevel, isFalse);
      expect(t.getSize(_inPlayer(find.byType(SoundWave))).height, 0);
      await setSoundWave(true);
      expect(const MpvSound().measuresLevel, isTrue);
      expect(mpv.JustAudioMpv.meter, isTrue);
    });

    testWidgets('an mpv that can\'t measure the sound (Windows\'): no wave, its switch is greyed out and says why', (t) async {
      mpv.JustAudioMpv.filtersHere = const {'equalizer'};
      addTearDown(() => mpv.JustAudioMpv.filtersHere = null);
      await pumpDesktop(t, '/player');
      expect(const MpvSound().measuresLevel, isFalse);
      expect(t.getSize(_inPlayer(find.byType(SoundWave))).height, 0);
      await t.pumpWidget(const ProviderScope(child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: DesktopSettings())))));
      await t.pump();
      final row = find.widgetWithText(SwitchListTile, 'Sound wave in the full-screen player');
      expect(t.widget<SwitchListTile>(row).onChanged, isNull);
      expect(t.widget<SwitchListTile>(row).value, isFalse);
      expect(find.descendant(of: row, matching: find.textContaining("Doesn't work on this computer")), findsOneWidget);
    });

    testWidgets('its backdrop is the cover\'s colours with no blur over the window', (t) async {
      await pumpDesktop(t, '/player');
      expect(_inPlayer(find.byType(ImageFiltered)), findsNothing);
    });
  });

  group('measuring the sound (mpv)', () {
    test('the meter goes last in the chain and leaves the rest as it was', () {
      expect(mpv.MediaKitPlayer.filterChain('', 1, 0, meter: true), mpv.MediaKitPlayer.meterFilter);
      expect(
        mpv.MediaKitPlayer.filterChain('a=1', 1.1, 2.5, meter: true),
        'rubberband=pitch-scale=1.1000,lavfi=[a=1,volume=volume=2.50dB],${mpv.MediaKitPlayer.meterFilter}',
      );
      expect(mpv.MediaKitPlayer.filterChain('a=1', 1, 0), 'lavfi=[a=1]');
      expect(mpv.MediaKitPlayer.meterFilter, startsWith('@meter:lavfi=['));
    });
    test('only an FFmpeg that knows the meter\'s options gets it', () {
      for (final v in ['6.1.1-3ubuntu5', '7.1', 'n7.0.2', '5.1.6', 'N-117620-g1e7d2007c3', 'git-2025-03-01-abc123']) {
        expect(mpv.MediaKitPlayer.meterWorksOn(v), isTrue, reason: v);
      }
      for (final v in ['4.4.2-0ubuntu0.22.04.1', '3.4.11', 'n4.2', '', '  ', 'unknown']) {
        expect(mpv.MediaKitPlayer.meterWorksOn(v), isFalse, reason: v);
      }
    });
    test('reads the peak and the loudness out of what mpv reports', () {
      expect(
        mpv.MediaKitPlayer.parseLevel(
          '{"lavfi.astats.Overall.Peak_level":"-21.020367","lavfi.astats.Overall.RMS_level":"-24.636031"}',
        ),
        (-21.020367, -24.636031),
      );
      // silence, a reading above full scale, and nothing to read
      expect(
        mpv.MediaKitPlayer.parseLevel('{"lavfi.astats.Overall.Peak_level":"-inf","lavfi.astats.Overall.RMS_level":"-inf"}'),
        (-120.0, -120.0),
      );
      expect(
        mpv.MediaKitPlayer.parseLevel('{"lavfi.astats.Overall.Peak_level":"1.5","lavfi.astats.Overall.RMS_level":"-300"}'),
        (0.0, -120.0),
      );
      expect(mpv.MediaKitPlayer.parseLevel(''), isNull);
      expect(mpv.MediaKitPlayer.parseLevel('{"lavfi.astats.Overall.Peak_level":"-3.0"}'), isNull);
      expect(mpv.MediaKitPlayer.parseLevel('{"lavfi.astats.Overall.Peak_level":"x","lavfi.astats.Overall.RMS_level":"y"}'), isNull);
    });
    test('with no player open there is no reading', () async {
      expect(await mpv.JustAudioMpv.level(), isNull);
    });
  });
}
