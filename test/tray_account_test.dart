import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:flutter_test/flutter_test.dart';

import 'package:encore/desktop/account_menu.dart';
import 'package:encore_core/data/accounts.dart';

import 'support/ui_rig.dart';

// The tray's "Switch account" once a page opened from the full-screen player (a second window over the first, with
// its own top bar) is left again.

void main() {
  setUpAll(setUpRig);

  for (final leave in ['Back', 'the sidebar']) {
    testWidgets('it still switches after an artist opened from the player is left by $leave', (t) async {
      final router = await pumpDesktop(t, '/home', accounts: const [('https://friend.example.org', 'sam')]);
      router.push('/player');
      await settle(t);
      await t.tap(find.text('Marisol Vega').last);
      await settle(t);
      expect(router.state.uri.path, startsWith('/artist/'));
      if (leave == 'Back') {
        router.pop();
        await settle(t);
        router.pop();
      } else {
        router.go('/home');
      }
      await settle(t);
      final c = ProviderScope.containerOf(t.element(find.byType(TopBarAccountButton)));
      final accounts = await c.read(accountsProvider.future);
      trayAccountClick('account:switch:${accounts.firstWhere((e) => !e.current).id}', accounts);
      await settle(t);
      expect(switchesAsked, ['sam']);
    });
  }
}
