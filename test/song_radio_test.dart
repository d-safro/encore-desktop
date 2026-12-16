// Song radio on the desktop, as on the phone: a button for it where the player is (the player bar, the Now
// playing panel, Ctrl+Shift+R), and a page of the window for the radio itself, which Back and Forward come back
// to without starting it again.
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/now_playing.dart';
import 'package:encore/desktop/shell.dart';
import 'package:encore/desktop/shortcuts.dart';
import 'package:encore_core/data/models.dart';
import 'package:encore_core/playback/handler.dart';
import 'package:encore_core/ui/screens/radio.dart';
import 'package:encore_core/ui/widgets.dart';

import 'support/fake_server.dart' show songJson;
import 'support/ui_rig.dart';

Finder _inBar(Finder f) => find.descendant(of: find.byType(PlayerBar), matching: f);
Finder _onPage(Finder f) => find.descendant(of: find.byType(SongRadioScreen), matching: f);
String _at(GoRouter r) => r.state.uri.toString();

/// The player says its queue changed (what the real one does when a radio starts or another queue replaces it).
Future<void> _queueChanged(WidgetTester t) async {
  audioHandler.queue.add([...audioHandler.queue.value]);
  await settle(t);
}

void main() {
  setUpAll(setUpRig);

  final playing = Song.fromJson(songJson(0, 0));
  const button = 'Song radio (Ctrl+Shift+R)';
  final lit = 'Song radio · ${playing.title} (Ctrl+Shift+R)';

  group('the player bar\'s Song radio button', () {
    testWidgets('starts a radio from the playing song and shows its page', (t) async {
      final router = await pumpDesktop(t, '/home');
      await t.tap(_inBar(find.byTooltip(button)));
      await settle(t);
      expect(radiosAsked, [playing.id]);
      expect(_at(router), '/song-radio/${playing.id}');
      // the page: inside the window (sidebar and player bar still there), the song's name big, what's next
      expect(find.byType(PlayerBar), findsOneWidget);
      expect(_onPage(find.text('SONG RADIO')), findsOneWidget);
      expect(_onPage(find.text(playing.title)), findsWidgets);
      expect(_onPage(find.text('Up next')), findsOneWidget);
      expect(_onPage(find.byType(SongTile)), findsNWidgets(5)); // the queue after the playing song
      // no second back arrow: the window's own ‹ › do that
      expect(_onPage(find.byType(BackButton)), findsNothing);
    });

    testWidgets('is lit while a radio plays, and then only shows its page', (t) async {
      final router = await pumpDesktop(t, '/home');
      await t.tap(_inBar(find.byTooltip(button)));
      await settle(t);
      final icon = t.widget<Icon>(_inBar(find.byIcon(Icons.radio_rounded)));
      expect(icon.color, Theme.of(t.element(find.byType(PlayerBar))).colorScheme.primary);
      // a second click, on the page already: nothing restarts, no second copy of the page
      await t.tap(_inBar(find.byTooltip(lit)));
      await settle(t);
      expect(radiosAsked, [playing.id]);
      router.pop();
      await settle(t);
      expect(_at(router), '/home');
      // from another page: back to the radio's page, the radio as it was
      await t.tap(_inBar(find.byTooltip(lit)));
      await settle(t);
      expect(_at(router), '/song-radio/${playing.id}');
      expect(radiosAsked, [playing.id]);
    });

    testWidgets('Ctrl+Shift+R does the same', (t) async {
      final router = await pumpDesktop(t, '/home');
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyR);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(t);
      expect(radiosAsked, [playing.id]);
      expect(_at(router), '/song-radio/${playing.id}');
      expect(desktopShortcuts.where((s) => s.id == 'radio').single.keys, 'Ctrl+Shift+R');
    });

    testWidgets('isn\'t there for an internet radio station (there\'s no song to go by)', (t) async {
      await pumpDesktop(t, '/home');
      audioHandler.radioStation = const InternetRadio('r1', 'Radio One', 'https://example.test/s', '');
      await _queueChanged(t);
      expect(_inBar(find.byIcon(Icons.radio_rounded)), findsNothing);
    });

    testWidgets('a narrow window: it moves into the ⋯ menu, and works from there', (t) async {
      final router = await pumpDesktop(t, '/home', size: const Size(820, 700));
      expect(_inBar(find.byTooltip(button)), findsNothing);
      await t.tap(_inBar(find.byTooltip('More')));
      await settle(t);
      await t.tap(find.text('Song radio'));
      await settle(t);
      expect(radiosAsked, [playing.id]);
      expect(_at(router), '/song-radio/${playing.id}');
    });
  });

  group('the radio\'s page', () {
    testWidgets('Back and Forward come back to it without starting the radio again', (t) async {
      final router = await pumpDesktop(t, '/home');
      await t.tap(_inBar(find.byTooltip(button)));
      await settle(t);
      await t.tap(find.byTooltip('Back (Alt+←)'));
      await settle(t);
      expect(_at(router), '/home');
      // meanwhile an album is played: the radio is over
      audioHandler.radioSeed = null;
      await _queueChanged(t);
      await t.tap(find.byTooltip('Forward (Alt+→)'));
      await settle(t);
      expect(_at(router), '/song-radio/${playing.id}');
      expect(radiosAsked, [playing.id], reason: 'coming back to the page must not take over what plays now');
      expect(_onPage(find.text('Up next')), findsNothing);
      // the page offers to start it again
      await t.tap(_onPage(find.text('Start this radio')));
      await settle(t);
      expect(radiosAsked, [playing.id, playing.id]);
      expect(_onPage(find.text('Up next')), findsOneWidget);
    });

    testWidgets('its round button pauses and plays the radio; started again once something else plays', (t) async {
      await pumpDesktop(t, '/home');
      await t.tap(_inBar(find.byTooltip(button)));
      await settle(t);
      expect(_onPage(find.byTooltip('Play')), findsOneWidget); // (the pretend player is paused)
      audioHandler.radioSeed = null;
      await _queueChanged(t);
      await t.tap(_onPage(find.byTooltip('Start this radio')));
      await settle(t);
      expect(radiosAsked, [playing.id, playing.id]);
    });

    testWidgets('says so when the server has no songs like it', (t) async {
      await pumpDesktop(t, '/home');
      radioFindsSongs = false;
      await t.tap(_inBar(find.byTooltip(button)));
      await settle(t);
      expect(_onPage(find.textContaining('No sound-alikes for this song yet')), findsOneWidget);
      expect(_onPage(find.text('Up next')), findsNothing);
      expect(_inBar(find.byTooltip(button)), findsOneWidget); // not lit: no radio plays
    });

    testWidgets('opened by its address alone (a restart, a link): the song is asked from the server', (t) async {
      final router = await pumpDesktop(t, '/song-radio/s3-2');
      final song = Song.fromJson(songJson(3, 2));
      expect(_at(router), '/song-radio/s3-2');
      expect(_onPage(find.text(song.title)), findsWidgets);
      expect(radiosAsked, isEmpty);
      expect(_onPage(find.text('Start this radio')), findsOneWidget);
    });

    testWidgets('fits a narrow window and the light theme', (t) async {
      // (a layout that overflows fails the test by itself)
      await pumpDesktop(t, '/home', size: const Size(820, 700), theme: 'light', extraPrefs: {'sidePanel': 'nowPlaying'});
      await t.tap(_inBar(find.byTooltip('More')));
      await settle(t);
      await t.tap(find.text('Song radio'));
      await settle(t);
      expect(_onPage(find.text('SONG RADIO')), findsOneWidget);
      // (a narrow page stacks the cover over the name, like an album's: the songs are a scroll away)
      await t.drag(_onPage(find.byType(ListView)), const Offset(0, -300));
      await settle(t);
      expect(_onPage(find.text('Up next')), findsOneWidget);
    });
  });

  testWidgets('a song\'s right-click menu: Song radio opens the page in the window', (t) async {
    final router = await pumpDesktop(t, '/album/al2');
    final row = find.byType(SongTile).first;
    final song = t.widget<SongTile>(row).song;
    await t.tap(row, buttons: kSecondaryButton);
    await settle(t);
    await t.tap(find.text('Song radio'));
    await settle(t);
    expect(radiosAsked, [song.id]);
    expect(_at(router), '/song-radio/${song.id}');
    expect(find.byType(PlayerBar), findsOneWidget);
    expect(_onPage(find.text('SONG RADIO')), findsOneWidget);
  });

  group('the Now playing panel', () {
    testWidgets('has a Song radio button beside Lyrics and Queue', (t) async {
      final router = await pumpDesktop(t, '/home', extraPrefs: {'sidePanel': 'nowPlaying'});
      final chip = find.descendant(of: find.byType(NowPlayingPanel), matching: find.text('Song radio'));
      expect(chip, findsOneWidget);
      await t.tap(chip);
      await settle(t);
      expect(radiosAsked, [playing.id]);
      expect(_at(router), '/song-radio/${playing.id}');
    });

    testWidgets('says a radio is playing, and its name opens the radio\'s page', (t) async {
      final router = await pumpDesktop(t, '/home', extraPrefs: {'sidePanel': 'nowPlaying'});
      await t.tap(_inBar(find.byTooltip(button)));
      await settle(t);
      router.pop();
      await settle(t);
      final name = find.descendant(of: find.byType(NowPlayingPanel), matching: find.text('Song radio · ${playing.title}'));
      expect(name, findsOneWidget);
      await t.tap(name);
      await settle(t);
      expect(_at(router), '/song-radio/${playing.id}');
      expect(radiosAsked, [playing.id]);
    });
  });
}
