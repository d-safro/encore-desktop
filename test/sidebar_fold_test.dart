// The sidebar folds to a strip of icons, as the side panel on the right closes: its « button, Ctrl+B, or its edge
// dragged narrow. Folded, every row is its icon (a playlist: its cover) with its name in a tooltip, and the page
// gets the room.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey, SystemMouseCursors;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/desktop.dart' show minWindowSize;
import 'package:encore/desktop/now_playing.dart';
import 'package:encore/desktop/shell.dart';
import 'package:encore/desktop/shortcuts.dart';
import 'package:encore_core/core/settings.dart' show prefs;

import 'support/fake_server.dart' show playlistNames;
import 'support/ui_rig.dart';

const _fold = 'Fold the sidebar (Ctrl+B)', _open = 'Open the sidebar (Ctrl+B)';

/// The sidebar's edge, which is dragged to resize it (the first of the window's two).
Finder get _edge =>
    find.byWidgetPredicate((w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn).first;

/// How wide the sidebar is: from the window's 8 px margin to its edge.
double _width(WidgetTester t) => t.getTopLeft(_edge).dx - 8;

/// A folded sidebar's row or button by the name in its tooltip (the page can have a tooltip of the same name).
Finder _tip(String name) => find.byElementPredicate((e) {
  final w = e.widget;
  if (w is! Tooltip || w.message != name) return false;
  final box = e.renderObject;
  return box is RenderBox && box.localToGlobal(Offset.zero).dx < 8 + sidebarRail;
});

String _at(GoRouter r) => r.state.uri.toString();

Future<void> _ctrlB(WidgetTester t) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await t.sendKeyEvent(LogicalKeyboardKey.keyB);
  await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await settle(t);
}

void main() {
  setUpAll(setUpRig);

  group('folding the sidebar', () {
    testWidgets('its « button folds it to a strip of icons, » opens it as wide as it was', (t) async {
      await pumpDesktop(t, '/home', extraPrefs: {'sidebarWidth': 300.0});
      expect(_width(t), 300);
      expect(find.text('YOUR LIBRARY'), findsOneWidget);
      await t.tap(find.byTooltip(_fold));
      await settle(t);
      expect(_width(t), sidebarRail);
      expect(prefs.getBool('sidebarCollapsed'), isTrue);
      // no names, no section titles: icons with their names in tooltips
      expect(find.text('YOUR LIBRARY'), findsNothing);
      expect(find.text('PLAYLISTS'), findsNothing);
      final words = find.byType(Text).evaluate().where((e) => t.getTopLeft(find.byElementPredicate((x) => x == e)).dx < 8 + sidebarRail);
      expect(words, isEmpty);
      for (final name in ['Home', 'Search', 'Discover', 'Radio stations', 'Liked songs', 'Settings']) {
        expect(_tip(name), findsOneWidget, reason: name);
      }
      expect(find.byTooltip(_fold), findsNothing);
      await t.tap(find.byTooltip(_open));
      await settle(t);
      expect(_width(t), 300);
      expect(prefs.getBool('sidebarCollapsed'), isFalse);
      expect(find.text('YOUR LIBRARY'), findsOneWidget);
    });

    testWidgets('Ctrl+B does the same, also while typing in the search box', (t) async {
      await pumpDesktop(t, '/home');
      await _ctrlB(t);
      expect(_width(t), sidebarRail);
      await t.tap(find.byType(TextField).first);
      await t.pump();
      await _ctrlB(t);
      expect(_width(t), greaterThanOrEqualTo(sidebarMin));
      final listed = desktopShortcuts.where((s) => s.id == 'sidebar').single;
      expect((listed.keys, listed.label), ('Ctrl+B', 'Fold / open the sidebar'));
    });

    testWidgets('it stays folded the next time the app opens', (t) async {
      await pumpDesktop(t, '/home', extraPrefs: {'sidebarCollapsed': true});
      expect(_width(t), sidebarRail);
      expect(find.byTooltip(_open), findsOneWidget);
    });

    testWidgets('the page gets the room', (t) async {
      await pumpDesktop(t, '/home');
      final page = find.textContaining('Good ');
      final before = t.getTopLeft(page).dx;
      await _ctrlB(t);
      expect(before - t.getTopLeft(page).dx, 248 - sidebarRail);
    });
  });

  group('the folded sidebar', () {
    testWidgets('an icon goes where its row did, and shows where you are', (t) async {
      final router = await pumpDesktop(t, '/home', extraPrefs: {'sidebarCollapsed': true});
      Color? iconColor(IconData i) => t.widget<Icon>(find.byIcon(i).first).color;
      final primary = Theme.of(t.element(_tip('Home'))).colorScheme.primary;
      expect(iconColor(Icons.home_rounded), primary);
      await t.tap(_tip('Radio stations'));
      await settle(t);
      expect(_at(router), '/radio');
      expect(iconColor(Icons.cell_tower_rounded), primary);
      expect(iconColor(Icons.home_rounded), isNot(primary));
      await t.tap(_tip('Settings'));
      await settle(t);
      expect(_at(router), '/settings');
    });

    testWidgets('a playlist is its cover, named in a tooltip, and opens', (t) async {
      final router = await pumpDesktop(t, '/home', extraPrefs: {'sidebarCollapsed': true});
      final row = _tip(playlistNames.first);
      expect(row, findsOneWidget);
      expect(t.getSize(row).width, lessThanOrEqualTo(sidebarRail));
      await t.tap(row);
      await settle(t);
      expect(_at(router), '/playlist/pl0');
      // and a new one can still be made from here
      expect(_tip('New playlist'), findsOneWidget);
    });

    testWidgets('every row is named for a screen reader', (t) async {
      final sem = t.ensureSemantics();
      await pumpDesktop(t, '/home', extraPrefs: {'sidebarCollapsed': true});
      for (final name in ['Home', 'Search', 'Liked songs', playlistNames.first]) {
        expect(find.bySemanticsLabel(name), findsWidgets, reason: name);
      }
      sem.dispose();
    });

    for (final theme in ['dark', 'light']) {
      testWidgets('fits the smallest window, folded and open ($theme)', (t) async {
        await pumpDesktop(t, '/home', size: minWindowSize, theme: theme, extraPrefs: {'sidebarCollapsed': true});
        expect(_width(t), sidebarRail);
        await _ctrlB(t);
        expect(_width(t), greaterThanOrEqualTo(sidebarMin));
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('leaves room for the side panel in a window too narrow for both', (t) async {
      // 1100 wide: sidebar (248) + panel (360) leave the page less than it needs; the strip of icons doesn't
      await pumpDesktop(t, '/home', size: const Size(1100, 800), extraPrefs: {'sidePanel': 'nowPlaying'});
      expect(find.byType(NowPlayingPanel), findsNothing);
      await _ctrlB(t);
      expect(find.byType(NowPlayingPanel), findsOneWidget);
    });
  });

  group('in a narrow window', () {
    void size(WidgetTester t, double w) => t.view.physicalSize = Size(w, 700) * t.view.devicePixelRatio;

    testWidgets('it folds by itself, and a wide window has it as you left it', (t) async {
      await pumpDesktop(t, '/home', extraPrefs: {'sidebarWidth': 300.0});
      expect(_width(t), 300);
      size(t, sidebarNarrowWindow - 1);
      await settle(t);
      expect(_width(t), sidebarRail);
      expect(prefs.getBool('sidebarCollapsed') ?? false, isFalse); // the window's doing, not a choice
      size(t, 1300);
      await settle(t);
      expect(_width(t), 300);
    });

    testWidgets('» still opens it there, and « folds it again without changing the wide window\'s', (t) async {
      await pumpDesktop(t, '/home', size: minWindowSize);
      expect(_width(t), sidebarRail);
      await t.tap(find.byTooltip(_open));
      await settle(t);
      expect(_width(t), greaterThanOrEqualTo(sidebarMin));
      await t.tap(find.byTooltip(_fold));
      await settle(t);
      expect(_width(t), sidebarRail);
      expect(prefs.getBool('sidebarCollapsed') ?? false, isFalse);
      size(t, 1300);
      await settle(t);
      expect(_width(t), 248);
    });

    testWidgets('folded by hand in a wide window, it stays folded in both', (t) async {
      await pumpDesktop(t, '/home', extraPrefs: {'sidebarCollapsed': true});
      size(t, 800);
      await settle(t);
      expect(_width(t), sidebarRail);
      size(t, 1300);
      await settle(t);
      expect(_width(t), sidebarRail);
    });
  });

  group('dragging the sidebar\'s edge', () {
    Future<TestGesture> grab(WidgetTester t) async {
      final g = await t.startGesture(t.getCenter(_edge), kind: PointerDeviceKind.mouse);
      addTearDown(g.removePointer);
      return g;
    }

    testWidgets('narrow folds it, and it opens again at the width it had', (t) async {
      await pumpDesktop(t, '/home', extraPrefs: {'sidebarWidth': 280.0});
      final g = await grab(t);
      await g.moveBy(const Offset(-60, 0));
      await t.pump();
      expect(_width(t), inInclusiveRange(sidebarMin, 230)); // follows the mouse
      await g.moveBy(const Offset(-60, 0));
      await t.pump();
      expect(_width(t), sidebarMin); // no narrower than this while it's open…
      await g.moveBy(const Offset(-60, 0));
      await t.pump();
      expect(_width(t), sidebarRail); // …until it's pulled well past: then it folds
      await g.up();
      await settle(t);
      expect(_width(t), sidebarRail);
      expect(prefs.getBool('sidebarCollapsed'), isTrue);
      expect(prefs.getDouble('sidebarWidth'), 280);
      await t.tap(find.byTooltip(_open));
      await settle(t);
      expect(_width(t), 280);
    });

    testWidgets('pulled back out in the same drag, it opens again', (t) async {
      await pumpDesktop(t, '/home');
      final g = await grab(t);
      await g.moveBy(const Offset(-200, 0));
      await t.pump();
      expect(_width(t), sidebarRail);
      await g.moveBy(const Offset(230, 0));
      await t.pump();
      expect(_width(t), inInclusiveRange(sidebarMin, sidebarMax));
      await g.up();
      await settle(t);
      expect(prefs.getBool('sidebarCollapsed'), isFalse);
      expect(find.text('YOUR LIBRARY'), findsOneWidget);
    });

    testWidgets('the folded strip dragged wide opens it', (t) async {
      await pumpDesktop(t, '/home', extraPrefs: {'sidebarCollapsed': true});
      final g = await grab(t);
      await g.moveBy(const Offset(40, 0));
      await t.pump();
      expect(_width(t), sidebarRail); // a small pull: still folded
      await g.moveBy(const Offset(200, 0));
      await t.pump();
      await g.up();
      await settle(t);
      expect(_width(t), inInclusiveRange(sidebarMin, sidebarMax));
      expect(prefs.getBool('sidebarCollapsed'), isFalse);
      expect(find.byTooltip(_fold), findsOneWidget);
    });
  });
}
