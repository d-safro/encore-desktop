// The keyboard shortcuts in the real window (shell, router, screens) with a pretend server and player.
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/shell.dart';
import 'package:encore_core/data/models.dart' show Playlist;
import 'package:encore_core/ui/screens/player.dart' show PlayerScreen, QueueScreen;
import 'package:encore_core/ui/screens/playlist_edit.dart' show PlaylistEditScreen;
import 'package:encore_core/ui/widgets.dart' show SongTile;

import 'support/ui_rig.dart';

final _linux = TargetPlatformVariant.only(TargetPlatform.linux); // (a click outside a text field leaves it)

Future<void> _key(WidgetTester t, LogicalKeyboardKey k, {bool ctrl = false, bool shift = false, bool alt = false}) async {
  if (ctrl) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  if (alt) await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await t.sendKeyEvent(k);
  if (alt) await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (ctrl) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await settle(t);
}

Future<void> _click(WidgetTester t, Finder f) async {
  await t.tap(f, kind: PointerDeviceKind.mouse);
  await settle(t);
}

void main() {
  setUpAll(setUpRig);

  Future<void> openPlayer(WidgetTester t) async {
    await _key(t, LogicalKeyboardKey.keyP, ctrl: true);
    expect(find.byType(PlayerScreen), findsOneWidget);
  }

  group('pages over the window', () {
    testWidgets('the full-screen player: Space plays, the skips skip', (t) async {
      await pumpDesktop(t, '/home');
      await openPlayer(t);
      await _key(t, LogicalKeyboardKey.space);
      await _key(t, LogicalKeyboardKey.arrowRight, ctrl: true);
      await _key(t, LogicalKeyboardKey.arrowRight, shift: true);
      expect(keysDid, ['play', 'next']);
      expect(skipsAsked, hasLength(1));
      expect(find.byType(PlayerScreen), findsOneWidget);
    }, variant: _linux);

    for (final (name, key, ctrl, alt) in [
      ('Esc', LogicalKeyboardKey.escape, false, false),
      ('Alt+←', LogicalKeyboardKey.arrowLeft, false, true),
      ('Ctrl+P', LogicalKeyboardKey.keyP, true, false),
    ]) {
      testWidgets('$name closes the full-screen player, however it was opened', (t) async {
        await pumpDesktop(t, '/home');
        await openPlayer(t);
        await _key(t, key, ctrl: ctrl, alt: alt);
        expect(find.byType(PlayerScreen), findsNothing);
        expect(t.widget<DesktopShell>(find.byType(DesktopShell)).location, '/home');
        await _click(t, find.byTooltip('Full-screen player (Ctrl+P)'));
        await _key(t, key, ctrl: ctrl, alt: alt);
        expect(find.byType(PlayerScreen), findsNothing);
        await _key(t, LogicalKeyboardKey.space);
        expect(keysDid, ['play'], reason: 'the window has the keyboard again');
      }, variant: _linux);
    }

    testWidgets('the queue as a page: Space plays, Esc and its own shortcut close it', (t) async {
      await pumpDesktop(t, '/home', size: const Size(1000, 700));
      for (final esc in [true, false]) {
        keysDid.clear();
        await _key(t, LogicalKeyboardKey.keyQ, ctrl: true, shift: true);
        expect(find.byType(QueueScreen), findsOneWidget);
        await _key(t, LogicalKeyboardKey.space);
        expect(keysDid, ['play']);
        esc
            ? await _key(t, LogicalKeyboardKey.escape)
            : await _key(t, LogicalKeyboardKey.keyQ, ctrl: true, shift: true);
        expect(find.byType(QueueScreen), findsNothing);
      }
    }, variant: _linux);

    testWidgets('the queue opened from the player: Ctrl+P goes back to that player, not to a second one', (t) async {
      await pumpDesktop(t, '/home');
      await openPlayer(t);
      await _key(t, LogicalKeyboardKey.keyQ, ctrl: true, shift: true);
      expect(find.byType(QueueScreen).hitTestable(), findsOneWidget);
      await _key(t, LogicalKeyboardKey.keyP, ctrl: true);
      expect(find.byType(QueueScreen), findsNothing);
      expect(find.byType(PlayerScreen, skipOffstage: false), findsOneWidget);
    }, variant: _linux);

    testWidgets('Ctrl+F leaves the player for the search box', (t) async {
      await pumpDesktop(t, '/home');
      await openPlayer(t);
      await _key(t, LogicalKeyboardKey.keyF, ctrl: true);
      expect(find.byType(PlayerScreen), findsNothing);
      expect(desktopSearchFocus.hasPrimaryFocus, isTrue);
      await _key(t, LogicalKeyboardKey.space);
      expect(keysDid, isEmpty, reason: 'Space types there');
    }, variant: _linux);

    testWidgets('and what you type there after Ctrl+F searches, until a click gives the shortcuts back', (t) async {
      final router = await pumpDesktop(t, '/home');
      await openPlayer(t);
      await _key(t, LogicalKeyboardKey.keyF, ctrl: true);
      t.testTextInput.enterText('m');
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(desktopSearchFocus.hasPrimaryFocus, isTrue, reason: 'frame $i');
      }
      t.testTextInput.enterText('marisol');
      // (clicked away while the page that opens may not take the keyboard yet)
      await t.tapAt(const Offset(260, 500), kind: PointerDeviceKind.mouse);
      await t.pump();
      await _key(t, LogicalKeyboardKey.space);
      expect(keysDid, ['play']);
      expect(router.state.uri.toString(), startsWith('/search'));
      await openPlayer(t);
      await _key(t, LogicalKeyboardKey.escape);
      expect(find.byType(PlayerScreen), findsNothing);
      await _key(t, LogicalKeyboardKey.space);
      expect(keysDid, ['play', 'play']);
    }, variant: _linux);

    testWidgets('a dialog over the player keeps its keys: Esc closes the dialog, not the player', (t) async {
      await pumpDesktop(t, '/home');
      await openPlayer(t);
      showDialog<void>(
        context: t.element(find.byType(PlayerScreen)),
        builder: (_) => const AlertDialog(content: Text('A question')),
      );
      await settle(t);
      await _key(t, LogicalKeyboardKey.space);
      expect(keysDid, isEmpty);
      await _key(t, LogicalKeyboardKey.escape);
      expect(find.text('A question'), findsNothing);
      expect(find.byType(PlayerScreen), findsOneWidget);
      await _key(t, LogicalKeyboardKey.escape);
      expect(find.byType(PlayerScreen), findsNothing);
    }, variant: _linux);

    testWidgets('an editor with changes not saved yet stays: only Back leaves it, and that asks first', (t) async {
      await pumpDesktop(t, '/home');
      final editor = find.byType(PlaylistEditScreen);
      Navigator.of(t.element(find.byType(DesktopShell)), rootNavigator: true).push(
        MaterialPageRoute<void>(builder: (_) => const PlaylistEditScreen(playlist: Playlist(id: 'pl0', name: 'Mine'))),
      );
      await settle(t);
      await t.enterText(find.descendant(of: editor, matching: find.byType(TextField)).first, 'Another name');
      await settle(t);
      for (final k in [LogicalKeyboardKey.keyF, LogicalKeyboardKey.digit2, LogicalKeyboardKey.comma, LogicalKeyboardKey.keyP]) {
        await _key(t, k, ctrl: true);
        expect(editor.hitTestable(), findsOneWidget, reason: 'Ctrl+${k.keyLabel}');
      }
      expect(t.widget<DesktopShell>(find.byType(DesktopShell, skipOffstage: false)).location, '/home');
      await t.tapAt(const Offset(20, 700), kind: PointerDeviceKind.mouse); // out of the text field
      await _key(t, LogicalKeyboardKey.space);
      expect(keysDid, ['play']);
      await _key(t, LogicalKeyboardKey.escape);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(editor, findsOneWidget);
    }, variant: _linux);

    testWidgets('an artist opened from the player, and back: the shortcuts still work in both', (t) async {
      final router = await pumpDesktop(t, '/home');
      await openPlayer(t);
      router.push('/artist/ar0');
      await settle(t);
      await _key(t, LogicalKeyboardKey.space);
      expect(keysDid, ['play']);
      router.pop();
      await settle(t);
      expect(find.byType(PlayerScreen), findsOneWidget);
      await _key(t, LogicalKeyboardKey.space);
      expect(keysDid, ['play', 'play']);
      await _key(t, LogicalKeyboardKey.escape);
      expect(find.byType(PlayerScreen), findsNothing);
    }, variant: _linux);
  });

  group('after typing in the search box', () {
    testWidgets('a click elsewhere gives the shortcuts back', (t) async {
      await pumpDesktop(t, '/home');
      await _key(t, LogicalKeyboardKey.keyF, ctrl: true);
      await _key(t, LogicalKeyboardKey.space);
      expect(keysDid, isEmpty, reason: 'Space types in the box');
      await t.tapAt(const Offset(260, 400), kind: PointerDeviceKind.mouse);
      await settle(t);
      expect(desktopSearchFocus.hasFocus, isFalse);
      await _key(t, LogicalKeyboardKey.space);
      expect(keysDid, ['play']);
      await _key(t, LogicalKeyboardKey.keyF, ctrl: true);
      expect(desktopSearchFocus.hasFocus, isTrue);
    }, variant: _linux);

    testWidgets('search as you type, click a song, press Space', (t) async {
      final router = await pumpDesktop(t, '/home');
      router.go('/search');
      await settle(t);
      final box = find.byWidgetPredicate((w) => w is TextField && w.focusNode == desktopSearchFocus);
      await _click(t, box);
      await t.enterText(box, 'harbour');
      await t.pump(const Duration(seconds: 1));
      await settle(t);
      await _click(t, find.byType(SongTile).first);
      keysDid.clear();
      await _key(t, LogicalKeyboardKey.space);
      expect(keysDid, ['play']);
    }, variant: _linux);

    testWidgets('Enter on the same search again gives them back too', (t) async {
      final router = await pumpDesktop(t, '/home');
      router.go('/search?q=harbour');
      await settle(t);
      await _key(t, LogicalKeyboardKey.keyF, ctrl: true);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await settle(t);
      await _key(t, LogicalKeyboardKey.space);
      expect(keysDid, ['play']);
    }, variant: _linux);
  });
}
