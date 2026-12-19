// Your picture in the top bar (left of the bell) and the switcher it opens, and the tray menu's account entries:
// "Switch account ›" with the accounts saved here (the one in use ticked) and "Manage your account…".
import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/account_menu.dart';
import 'package:encore/desktop/desktop.dart' show minWindowSize;
import 'package:encore/desktop/notifications.dart';
import 'package:encore_core/data/account.dart' show SavedAccount;
import 'package:encore_core/data/accounts.dart';
import 'package:encore_core/ui/account_switcher.dart';
import 'package:encore_core/ui/screens/account.dart' show AccountScreen;

import 'support/ui_rig.dart';

Finder _tip(String starts) => find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').startsWith(starts));
Finder get _button => find.byType(TopBarAccountButton);
Finder get _panel => find.byType(AccountSwitcherPanel);

const _home = 'https://music.example.test';
const _friend = 'https://friend.example.org';
const _two = [(_home, 'kids'), (_friend, 'sam')];

AccountEntry _entry(String server, String user, {bool current = false, String name = ''}) => AccountEntry(
  SavedAccount(server, user, 'pw', 'encore.db'),
  AccountCard(displayName: name),
  current: current,
);

void main() {
  setUpAll(setUpRig);

  group('your picture in the top bar', () {
    for (final theme in ['dark', 'light']) {
      testWidgets('is left of the bell, shows your first letter and says who you are ($theme)', (t) async {
        await pumpDesktop(t, '/home', theme: theme);
        expect(_button, findsOneWidget);
        expect(t.getCenter(_button).dx, lessThan(t.getCenter(find.byType(NotificationsButton)).dx));
        expect((t.getTopLeft(_button).dy - t.getTopLeft(find.byType(NotificationsButton)).dy).abs(), lessThan(1));
        expect(find.descendant(of: _button, matching: find.text('D')), findsOneWidget, reason: 'demo has no picture');
        expect(_tip('demo · Your account'), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('your chosen picture instead of the letter', (t) async {
      await pumpDesktop(t, '/home', profile: (displayName: 'Dana', avatar: 'tok1'));
      final avatar = t.widget<AccountAvatar>(find.descendant(of: _button, matching: find.byType(AccountAvatar)));
      expect(avatar.token, 'tok1', reason: 'the picture is asked for, the letter only shows while it loads');
      expect(_tip('Dana · Your account'), findsOneWidget);
    });

    testWidgets('a click opens the switcher under it; Escape closes it', (t) async {
      await pumpDesktop(t, '/home', accounts: _two);
      await t.tap(_button);
      await settle(t);
      expect(_panel, findsOneWidget);
      expect(find.text('Manage your account'), findsOneWidget);
      expect(find.text('kids'), findsOneWidget);
      expect(find.text('sam'), findsOneWidget);
      expect(find.text('Add an account'), findsOneWidget);
      // hangs under the button, its right edge with the button's
      final panel = t.getRect(find.ancestor(of: _panel, matching: find.byType(Material)).first);
      final button = t.getRect(_button);
      expect(panel.top, greaterThanOrEqualTo(button.bottom));
      expect((panel.right - button.right).abs(), lessThan(1));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t);
      expect(_panel, findsNothing);
    });

    testWidgets('the keyboard gets there and through it', (t) async {
      await pumpDesktop(t, '/home', accounts: _two);
      final focus = find.descendant(of: _button, matching: find.byType(IconButton));
      Focus.of(t.element(find.descendant(of: focus, matching: find.byType(AccountAvatar)))).requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(t);
      expect(_panel, findsOneWidget);
      // Tab reaches Manage your account, each account and Add an account
      final reached = <String>{};
      for (var i = 0; i < 8; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
        final f = FocusManager.instance.primaryFocus?.context;
        if (f == null) continue;
        for (final label in ['Manage your account', 'kids', 'sam', 'Add an account']) {
          if (find.descendant(of: find.byElementPredicate((e) => e == f), matching: find.text(label)).evaluate().isNotEmpty) {
            reached.add(label);
          }
        }
      }
      expect(reached, {'Manage your account', 'kids', 'sam', 'Add an account'});
    });

    testWidgets('clicking another account switches to it', (t) async {
      await pumpDesktop(t, '/home', accounts: _two);
      await t.tap(_button);
      await settle(t);
      await t.tap(find.text('sam'));
      await settle(t);
      expect(switchesAsked, ['sam']);
      expect(_panel, findsNothing, reason: 'it closes once switched');
      expect(_tip('sam · Your account'), findsOneWidget, reason: 'the picture is now sam\'s');
    });

    testWidgets('Manage your account opens the account page', (t) async {
      await pumpDesktop(t, '/home');
      await t.tap(_button);
      await settle(t);
      await t.tap(find.text('Manage your account'));
      await settle(t);
      expect(find.byType(AccountScreen), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    for (final theme in ['dark', 'light']) {
      testWidgets('fits the narrowest window, the switcher open ($theme)', (t) async {
        await pumpDesktop(t, '/home', theme: theme, size: minWindowSize, accounts: _two);
        expect(_button, findsOneWidget);
        await t.tap(_button);
        await settle(t);
        final panel = t.getRect(find.ancestor(of: _panel, matching: find.byType(Material)).first);
        expect(panel.left, greaterThanOrEqualTo(0));
        expect(panel.bottom, lessThanOrEqualTo(minWindowSize.height));
        expect(t.takeException(), isNull);
      });
    }
  });

  group('the tray menu', () {
    final me = _entry(_home, 'demo', current: true);
    final kids = _entry(_home, 'kids');
    final sam = _entry(_friend, 'sam', name: 'Sam Rivers');

    test('Switch account with every account saved, the one in use ticked, then Manage your account', () {
      final items = trayAccountItems([me, kids, sam]);
      expect([for (final i in items) i.label], ['Switch account', 'Manage your account…']);
      final sub = items.first.submenu!.items!;
      expect([for (final i in sub) i.label], ['demo', 'kids', 'Sam Rivers']);
      expect([for (final i in sub) i.checked], [true, false, false]);
      expect(sub.every((i) => i.type == 'checkbox'), isTrue);
    });

    test('one account saved: nothing to switch to, only Manage your account', () {
      expect([for (final i in trayAccountItems([me])) i.label], ['Manage your account…']);
    });

    test('signed out: no account entries', () {
      expect(trayAccountItems(const []), isEmpty);
      expect(trayAccountItems([kids, sam]), isEmpty);
    });

    test('two accounts with one name say which server', () {
      final other = _entry(_friend, 'demo');
      final sub = trayAccountItems([me, other]).first.submenu!.items!;
      expect(sub.map((i) => i.label), ['demo (music.example.test)', 'demo (friend.example.org)']);
    });

    test('a click switches to that account; the one in use does nothing', () async {
      final asked = <String>[];
      var managed = 0;
      trayAccountActions = TrayAccountActions(switchTo: (e) async => asked.add(e.user), manage: () async => managed++);
      addTearDown(() => trayAccountActions = null);
      final all = [me, kids, sam];
      final sub = trayAccountItems(all).first.submenu!.items!;
      expect(trayAccountClick(sub[2].key, all), isTrue);
      expect(trayAccountClick(sub[0].key, all), isTrue);
      expect(trayAccountClick(trayManageKey, all), isTrue);
      expect(trayAccountClick('play', all), isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(asked, ['sam']);
      expect(managed, 1);
    });

    testWidgets('from the window: the tray switches, and Manage your account opens the account page', (t) async {
      await pumpDesktop(t, '/home', accounts: _two);
      final all = await t.runAsync(() => accountsOf(t));
      expect(all!.map((e) => e.user), ['demo', 'kids', 'sam']);
      final sub = trayAccountItems(all).first.submenu!.items!;
      trayAccountClick(sub[1].key, all);
      await settle(t);
      expect(switchesAsked, ['kids']);
      trayAccountClick(trayManageKey, all);
      await settle(t);
      expect(find.byType(AccountScreen), findsOneWidget);
    });
  });

  // pictures for the owner (ENCORE_SHOTS=folder flutter test --update-goldens test/account_button_test.dart)
  final shots = Platform.environment['ENCORE_SHOTS'];
  if (shots != null) {
    for (final theme in ['dark', 'light']) {
      for (final size in [const Size(1280, 800), minWindowSize]) {
        testWidgets('picture: $theme ${size.width.toInt()}', (t) async {
          debugDisableShadows = false; // real shadows, not the tests' black outline
          addTearDown(() => debugDisableShadows = true);
          await pumpDesktop(t, '/home', theme: theme, size: size, accounts: _two);
          await expectLater(find.byType(MaterialApp), matchesGoldenFile('$shots/top-bar-$theme-${size.width.toInt()}.png'));
          await t.tap(_button);
          await settle(t);
          await expectLater(find.byType(MaterialApp), matchesGoldenFile('$shots/switcher-$theme-${size.width.toInt()}.png'));
        });
      }
    }
  }
}

/// The accounts the window lists (as the tray gets them).
Future<List<AccountEntry>> accountsOf(WidgetTester t) {
  final c = ProviderScope.containerOf(t.element(find.byType(TopBarAccountButton)));
  return c.read(accountsProvider.future);
}
