import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tray_manager/tray_manager.dart' show Menu, MenuItem;

import 'package:encore_core/data/accounts.dart';
import 'package:encore_core/data/jam.dart';
import 'package:encore_core/ui/account_switcher.dart';

/// Your picture in the top bar (left of the bell) and the account entries of the tray menu. The switcher itself
/// (you, Manage your account, the other accounts saved here, Add an account) and switching are encore_core's
/// (ui/account_switcher.dart); this is where the desktop puts them.

/// Your picture as a button in the top bar: hovering it says who you are, clicking it (or Enter/Space on it)
/// opens the switcher under it. Escape or a click outside closes it.
class TopBarAccountButton extends ConsumerStatefulWidget {
  const TopBarAccountButton({super.key});
  @override
  ConsumerState<TopBarAccountButton> createState() => _TopBarAccountButtonState();
}

class _TopBarAccountButtonState extends ConsumerState<TopBarAccountButton> {
  late final TrayAccountActions _actions;

  @override
  void initState() {
    super.initState();
    // the tray's "Switch account" and "Manage your account" act through the window that's up
    _actions = TrayAccountActions(
      switchTo: (e) async {
        if (!mounted) return;
        // hosting a Jam, switching asks first: the window comes up for that question
        if (ref.read(jamProvider).active) await trayShowWindow?.call();
        if (mounted) await switchAccount(context, ref, e);
      },
      manage: () async {
        await trayShowWindow?.call();
        if (mounted) GoRouter.of(context).push('/account');
      },
    );
    _windows.add(_actions);
  }

  @override
  void dispose() {
    _windows.remove(_actions);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(currentAccountProvider);
    if (me == null) return const SizedBox.shrink();
    return Semantics(
      button: true,
      label: 'Your account: ${me.name}. Switch accounts',
      excludeSemantics: true,
      child: IconButton(
        tooltip: '${me.name} · Your account',
        onPressed: () => showAccountPanel(context),
        icon: EntryAvatar(me, size: 30),
      ),
    );
  }
}

/// The switcher in a panel hanging under [context]'s widget (the top-bar button), its right edge with the
/// button's, as the bell's list hangs under the bell.
Future<void> showAccountPanel(BuildContext context) {
  final box = context.findRenderObject() as RenderBox?;
  final screen = MediaQuery.sizeOf(context);
  final at = box == null ? Rect.fromLTWH(screen.width - 60, 8, 48, 48) : box.localToGlobal(Offset.zero) & box.size;
  final top = at.bottom + 4;
  final right = math.max(8.0, screen.width - at.right);
  return showDialog<void>(
    context: context,
    barrierColor: Colors.transparent,
    barrierLabel: 'Close',
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      return Stack(
        children: [
          Positioned(
            top: top,
            right: right,
            child: Material(
              elevation: 8,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              color: cs.surfaceContainerHigh,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: math.min(360, screen.width - 16),
                  minWidth: math.min(360, screen.width - 16),
                  maxHeight: math.max(160, screen.height - top - 12),
                ),
                child: const SingleChildScrollView(child: AccountSwitcherPanel()),
              ),
            ),
          ),
        ],
      );
    },
  );
}

// ── The tray menu's account entries ──

/// What the tray's account entries do: set by the top-bar button while the window shows Encore signed in.
class TrayAccountActions {
  const TrayAccountActions({required this.switchTo, required this.manage});
  final Future<void> Function(AccountEntry to) switchTo;
  final Future<void> Function() manage;
}

/// One for each top bar there is: a page opened from the full-screen player has a second one, over the first.
final _windows = <TrayAccountActions>[];
TrayAccountActions? get trayAccountActions => _windows.lastOrNull;
@visibleForTesting
set trayAccountActions(TrayAccountActions? a) => a == null ? _windows.clear() : _windows.add(a);

/// Brings the window up (desktop.dart sets it; null in tests).
Future<void> Function()? trayShowWindow;

const trayManageKey = 'account:manage';
const _switchPrefix = 'account:switch:';

/// The tray menu's account entries for the accounts saved here (the one in use first, as [accountsProvider]
/// lists them): "Switch account ›" with each of them, the one in use ticked, then "Manage your account…".
/// Signed out: none. With only one account saved there's nothing to switch to, so only "Manage your account…"
/// (adding a second account is a job for the window: its switcher has Add an account).
List<MenuItem> trayAccountItems(List<AccountEntry> accounts) {
  if (!accounts.any((e) => e.current)) return const [];
  // two accounts with the same name (on two servers, say) say which server
  String label(AccountEntry e) =>
      accounts.where((o) => o.name == e.name).length > 1 ? '${e.name} (${e.line})' : e.name;
  return [
    if (accounts.length > 1)
      MenuItem.submenu(
        key: 'account:switch',
        label: 'Switch account',
        submenu: Menu(
          items: [
            for (final e in accounts)
              MenuItem.checkbox(key: '$_switchPrefix${e.id}', label: label(e), checked: e.current),
          ],
        ),
      ),
    MenuItem(key: trayManageKey, label: 'Manage your account…'),
  ];
}

/// A click on one of [trayAccountItems]' entries: true when it was one. Clicking the account in use does nothing.
bool trayAccountClick(String? key, List<AccountEntry> accounts) {
  if (key == null) return false;
  final act = trayAccountActions;
  if (key == trayManageKey) {
    if (act != null) unawaited(act.manage());
    return true;
  }
  if (!key.startsWith(_switchPrefix)) return false;
  final id = key.substring(_switchPrefix.length);
  final to = accounts.where((e) => e.id == id).firstOrNull;
  if (to != null && !to.current && act != null) unawaited(act.switchTo(to));
  return true;
}
