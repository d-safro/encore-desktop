import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/shell.dart';
import 'package:encore_core/ui/screens/browse.dart';
import 'package:encore_core/ui/screens/discover.dart';
import 'package:encore_core/ui/screens/fix_details.dart';
import 'package:encore_core/ui/screens/player.dart' show PlayerScreen;

import 'support/ui_rig.dart';

// The window's Back is one step also where a page has no address of its own (a folder, a tool in Discover, an
// editor) and where the page lies over the full-screen player.

final linux = TargetPlatformVariant.only(TargetPlatform.linux);
final back = find.widgetWithIcon(IconButton, Icons.arrow_back_ios_new_rounded);
final forward = find.widgetWithIcon(IconButton, Icons.arrow_forward_ios_rounded);
String page(WidgetTester t) => t.widget<DesktopShell>(find.byType(DesktopShell).last).location;
String folders() => find
    .byType(FoldersScreen, skipOffstage: false)
    .evaluate()
    .map((e) => (e.widget as FoldersScreen).title ?? 'root')
    .join(' > ');

Future<void> click(WidgetTester t, Finder f) async {
  await t.tap(f, kind: PointerDeviceKind.mouse);
  await settle(t);
}

void main() {
  setUpAll(setUpRig);

  testWidgets('in Folders, Back goes up one folder at a time, then to the page before', (t) async {
    final router = await pumpDesktop(t, '/home');
    router.push('/folders');
    await settle(t);
    await click(t, find.descendant(of: find.byType(RowCard), matching: find.text('Marisol Vega')));
    await click(t, find.byType(RowCard).hitTestable().first);
    expect(folders(), startsWith('root > Marisol Vega > '));
    await click(t, back);
    expect(folders(), 'root > Marisol Vega');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    expect(folders(), 'root');
    expect(page(t), '/folders');
    await click(t, back);
    expect(page(t), '/home');
    await click(t, forward); // Forward knows the one page left, not one for each folder
    expect(page(t), '/folders');
    await click(t, back);
    expect(page(t), '/home');
  }, variant: linux);

  testWidgets('Back from a tool in Discover shows Discover', (t) async {
    final router = await pumpDesktop(t, '/album/al0');
    router.go('/discover');
    await settle(t);
    Navigator.of(t.element(find.byType(DiscoverScreen))).push(MaterialPageRoute(builder: (_) => const AlchemyScreen()));
    await settle(t);
    await click(t, back);
    expect(find.byType(AlchemyScreen), findsNothing);
    expect(page(t), '/discover');
  }, variant: linux);

  testWidgets('Back from Fix details shows the page it was opened from', (t) async {
    final router = await pumpDesktop(t, '/home');
    router.push('/album/al0');
    await settle(t);
    fixSongDetails(t.element(find.byType(AlbumScreen)), 's0-0');
    await settle(t);
    expect(find.byType(FixDetailsScreen), findsOneWidget);
    await click(t, back);
    expect(find.byType(FixDetailsScreen), findsNothing);
    expect(page(t), '/album/al0');
  }, variant: linux);

  testWidgets('Back from an artist opened in the full-screen player shows the player', (t) async {
    await pumpDesktop(t, '/home');
    await click(t, find.byTooltip('Full-screen player (Ctrl+P)'));
    await click(t, find.descendant(of: find.byType(PlayerScreen), matching: find.text('Marisol Vega')).first);
    expect(page(t), startsWith('/artist/'));
    await click(t, back.hitTestable());
    expect(find.byType(PlayerScreen).hitTestable(), findsOneWidget);
  }, variant: linux);
}
