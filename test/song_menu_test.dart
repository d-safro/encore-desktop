// A right click on a song, wherever it is shown, opens its menu at the pointer: a compact list, one line a row,
// in groups (play, keep, go to, suggestions, details), with the playlists of "Add to playlist ›" as a second
// menu where you clicked.
import 'dart:convert';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/desktop.dart' show minWindowSize;
import 'package:encore/desktop/now_playing.dart';
import 'package:encore/desktop/sheets.dart' show MenuLayout;
import 'package:encore/desktop/shell.dart';
import 'package:encore_core/data/models.dart';
import 'package:encore_core/ui/actions.dart' show PlaylistPickMenu;
import 'package:encore_core/ui/screens/player.dart' show PlayerScreen, PlayingMenuArea;
import 'package:encore_core/ui/screens/radio.dart';
import 'package:encore_core/ui/sheets.dart';
import 'package:encore_core/ui/widgets.dart';

import 'support/fake_server.dart' show playlistNames, songJson;
import 'support/ui_rig.dart';

Finder _inBar(Finder f) => find.descendant(of: find.byType(PlayerBar), matching: f);
String _at(GoRouter r) => r.state.uri.toString();

/// The open menu: the box its rows are in.
Finder get _menu => find.ancestor(of: find.byType(MenuTile).first, matching: find.byType(Material)).first;
Finder _row(String name) => find.widgetWithText(MenuTile, name);

Future<void> _rightClick(WidgetTester t, Finder f) async {
  await t.tap(f, buttons: kSecondaryButton);
  await settle(t);
}

Future<void> _close(WidgetTester t) async {
  await t.tapAt(const Offset(5, 5));
  await settle(t);
  expect(find.byType(MenuTile), findsNothing);
}

void main() {
  setUpAll(setUpRig);

  final playing = Song.fromJson(songJson(0, 0));

  group('a song\'s menu', () {
    testWidgets('one line a row, in groups, all of it in view', (t) async {
      await pumpDesktop(t, '/playlist/pl2');
      await _rightClick(t, find.byType(SongTile).at(2));
      const rows = [
        'Song radio', 'Play next', 'Add to queue', 'Mix to another song…', //
        'Like', 'Rate', 'Add to playlist', 'Download for offline', //
        'Go to album', 'Go to artist', 'Share', //
        'Don\'t suggest this song', 'Details',
      ];
      var last = 0.0;
      for (final name in rows) {
        final row = _row(name);
        expect(row, findsOneWidget, reason: name);
        final box = t.getRect(row);
        expect(box.top, greaterThan(last), reason: '$name comes after the row before it');
        expect(box.height, lessThanOrEqualTo(42), reason: '$name is one line');
        last = box.top;
      }
      // Song radio is the one way to "songs like this" (no Instant mix), and the heart row says Like, as hearts do
      expect(_row('Instant mix'), findsNothing);
      expect(_row('Add to favourites'), findsNothing);
      // lines between the groups: play | keep | go to | suggestions | details
      expect(find.byType(MenuDivider), findsNWidgets(4));
      for (final (above, below) in [
        ('Mix to another song…', 'Like'),
        ('Download for offline', 'Go to album'),
        ('Share', 'Don\'t suggest this song'),
      ]) {
        final line = find.byType(MenuDivider).evaluate().where((e) {
          final y = t.getCenter(find.byElementPredicate((x) => x == e)).dy;
          return y > t.getRect(_row(above)).bottom - 1 && y < t.getRect(_row(below)).top + 1;
        });
        expect(line.length, 1, reason: 'a line between $above and $below');
      }
      // what a row does is said when the mouse rests on it, not in a second line
      const hint = 'This song, then songs like it, without end';
      expect(find.text(hint), findsNothing);
      expect(find.descendant(of: _menu, matching: find.byTooltip(hint)), findsOneWidget);
      // narrow, and inside the window without scrolling
      final box = t.getRect(_menu);
      expect(box.width, lessThanOrEqualTo(MenuLayout.width));
      expect(box.top, greaterThanOrEqualTo(MenuLayout.margin));
      expect(box.bottom, lessThanOrEqualTo(800 - MenuLayout.margin));
      expect(t.getRect(_row('Details')).bottom, lessThanOrEqualTo(box.bottom));
      await _close(t);
    });

    testWidgets('in the smallest window it stays inside, and scrolls to its last row', (t) async {
      await pumpDesktop(t, '/home', size: minWindowSize);
      await _rightClick(t, _inBar(find.byType(Cover)).first);
      final box = t.getRect(_menu);
      expect(box.top, greaterThanOrEqualTo(MenuLayout.margin));
      expect(box.bottom, lessThanOrEqualTo(minWindowSize.height - MenuLayout.margin));
      expect(box.left, greaterThanOrEqualTo(MenuLayout.margin));
      final list = find.descendant(of: _menu, matching: find.byType(Scrollable)).first;
      await t.scrollUntilVisible(_row('Details'), 120, scrollable: list);
      expect(t.getRect(_row('Details')).bottom, lessThanOrEqualTo(box.bottom + 0.5));
      expect(t.takeException(), isNull);
    });

    testWidgets('Add to playlist › opens the playlists where you clicked, and adds to the one you pick', (t) async {
      await pumpDesktop(t, '/playlist/pl2');
      await _rightClick(t, find.byType(SongTile).at(1));
      final row = _row('Add to playlist');
      expect(find.descendant(of: row, matching: find.byIcon(Icons.chevron_right_rounded)), findsOneWidget);
      final at = t.getCenter(row);
      await t.tap(row);
      await settle(t);
      // the song's menu has gone; the playlists are a menu of the same kind, beside that click
      expect(find.byType(MenuTile), findsNothing);
      expect(find.byType(Dialog), findsNothing);
      final picker = find.byType(PlaylistPickMenu);
      expect(picker, findsOneWidget);
      final box = t.getRect(find.ancestor(of: picker, matching: find.byType(Material)).first);
      expect(box.width, lessThanOrEqualTo(MenuLayout.width));
      expect((box.left - at.dx).abs() < 2 || (box.right - at.dx).abs() < 2, isTrue);
      expect(box.bottom, lessThanOrEqualTo(800 - MenuLayout.margin));
      for (final name in ['New playlist', ...playlistNames.take(3)]) {
        expect(find.descendant(of: picker, matching: find.text(name)), findsOneWidget, reason: name);
      }
      await t.tap(find.descendant(of: picker, matching: find.text(playlistNames[1])));
      await settle(t);
      expect(picker, findsNothing);
      expect(find.textContaining(RegExp('^Added ".+" to ${RegExp.escape(playlistNames[1])}')), findsOneWidget);
    });
  });

  group('a right click on the playing song opens its menu', () {
    /// The menu is the playing song's: its name on top, and the rows asked for. No Play next / Add to queue:
    /// the song is already playing.
    void isPlayingMenu(WidgetTester t) {
      expect(find.descendant(of: _menu, matching: find.text(playing.title)), findsOneWidget);
      for (final name in ['Song radio', 'Add to playlist', 'Go to album']) {
        expect(_row(name), findsOneWidget, reason: name);
      }
      for (final name in ['Play next', 'Add to queue']) {
        expect(_row(name), findsNothing, reason: name);
      }
    }

    testWidgets('in the player bar: on the cover and on the name', (t) async {
      final router = await pumpDesktop(t, '/home');
      await _rightClick(t, _inBar(find.byType(Cover)).first);
      isPlayingMenu(t);
      expect(_at(router), '/home'); // (a left click on the cover opens the full player; this one didn't)
      final box = t.getRect(_menu);
      expect(box.bottom, lessThanOrEqualTo(800 - MenuLayout.margin)); // moved up: the bar is at the bottom
      await _close(t);
      await _rightClick(t, _inBar(find.text(playing.title)));
      isPlayingMenu(t);
      await _close(t);
      await _rightClick(t, _inBar(find.text(playing.artist)));
      isPlayingMenu(t);
    });

    testWidgets('and a left click there still does what it did', (t) async {
      final router = await pumpDesktop(t, '/home');
      await t.tap(_inBar(find.text(playing.title)));
      await settle(t);
      expect(find.byType(MenuTile), findsNothing);
      expect(_at(router), '/album/${playing.albumId}');
      await t.tap(_inBar(find.byType(Cover)).first);
      await settle(t);
      expect(_at(router), '/player');
    });

    testWidgets('in the Now playing panel: on the cover and on the name', (t) async {
      await pumpDesktop(t, '/home', size: const Size(1440, 900), extraPrefs: {'sidePanel': 'nowPlaying'});
      Finder inPanel(Finder f) => find.descendant(of: find.byType(NowPlayingPanel), matching: f);
      final areas = inPanel(find.byType(PlayingMenuArea));
      expect(areas, findsNWidgets(2));
      await _rightClick(t, areas.first);
      isPlayingMenu(t);
      await _close(t);
      await _rightClick(t, areas.last);
      isPlayingMenu(t);
    });

    testWidgets('in the full-screen player: on the cover and on the name', (t) async {
      await pumpDesktop(t, '/player');
      Finder inPlayer(Finder f) => find.descendant(of: find.byType(PlayerScreen), matching: f);
      await _rightClick(t, inPlayer(find.byWidgetPredicate((w) => w is Hero && w.tag == 'cover')));
      isPlayingMenu(t);
      await _close(t);
      await _rightClick(t, inPlayer(find.text(playing.title)).first);
      isPlayingMenu(t);
    });

    testWidgets('nothing playing: no menu, and nothing breaks', (t) async {
      await pumpDesktop(t, '/home', playing: false);
      final areas = _inBar(find.byType(PlayingMenuArea));
      if (areas.evaluate().isNotEmpty) await _rightClick(t, areas.first);
      expect(find.byType(MenuTile), findsNothing);
      expect(t.takeException(), isNull);
    });
  });

  group('an album\'s and an episode\'s menus are the same kind', () {
    testWidgets('an album: one line a row, play apart from keep', (t) async {
      await pumpDesktop(t, '/library?tab=2');
      await _rightClick(t, find.byType(AlbumCard).first);
      for (final name in ['Pin to Library', 'Play', 'Shuffle', 'Play next', 'Add to queue', 'Add to playlist']) {
        expect(_row(name), findsOneWidget, reason: name);
        expect(t.getSize(_row(name)).height, lessThanOrEqualTo(42), reason: name);
      }
      expect(find.byType(MenuDivider), findsNWidgets(2));
      // its playlists open as the second menu too
      await t.tap(_row('Add to playlist'));
      await settle(t);
      expect(find.byType(PlaylistPickMenu), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('an episode: what a row does is a tooltip, not a second line', (t) async {
      await pumpDesktop(t, '/home');
      await _rightClick(t, find.textContaining('Episode ').first);
      const hint = 'Kept even if the podcast removes it';
      expect(_row('Save on your server'), findsOneWidget);
      expect(t.getSize(_row('Save on your server')).height, lessThanOrEqualTo(42));
      expect(find.text(hint), findsNothing);
      expect(find.byTooltip(hint), findsOneWidget);
      expect(find.byType(MenuDivider), findsWidgets);
    });
  });

  group('and on a song elsewhere', () {
    testWidgets('the top of its song radio page', (t) async {
      await pumpDesktop(t, '/home');
      await t.tap(_inBar(find.byTooltip('Song radio (Ctrl+Shift+R)')));
      await settle(t);
      await _rightClick(t, find.descendant(of: find.byType(SongRadioScreen), matching: find.text('SONG RADIO')));
      expect(find.descendant(of: _menu, matching: find.text(playing.title)), findsOneWidget);
      expect(_row('Play next'), findsOneWidget);
    });

    testWidgets('a song among your recent searches (a search you typed has none)', (t) async {
      final song = Song.fromJson(songJson(3, 1));
      await pumpDesktop(t, '/search', extraPrefs: {
        'recentSearch': jsonEncode([
          {'kind': 'song', 'id': song.id, 'title': song.title, 'subtitle': song.artist, 'song': song.toJson()},
          {'kind': 'query', 'id': 'night drive', 'title': 'night drive'},
        ]),
      });
      await _rightClick(t, find.text('night drive'));
      expect(find.byType(MenuTile), findsNothing);
      await _rightClick(t, find.widgetWithText(ListTile, song.title));
      expect(find.descendant(of: _menu, matching: find.text(song.title)), findsOneWidget);
      expect(_row('Add to queue'), findsOneWidget);
      expect(_row('Song radio'), findsOneWidget);
    });
  });
}
