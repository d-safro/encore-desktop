import 'package:flutter/gestures.dart' show GestureBinding, PointerDownEvent, PointerEvent;
import 'package:flutter/services.dart' show HardwareKeyboard, KeyDownEvent, KeyEvent;
import 'package:material_ui/material_ui.dart';

import 'package:encore_core/core/appearance.dart';
import 'package:encore_core/ui/sheets.dart';

/// The desktop's menus and panels (see showAppSheet): a song's, an album's, an episode's or a station's menu
/// opens where you clicked, as a compact menu, and so do the playlists of "Add to playlist"; the phone's other
/// bottom sheets (devices, sound, Jam…) open as a dialog in the middle of the window.

/// Where and when the mouse last went down (the right click, or the ⋯ button, that opened a menu; inside a menu
/// too, on a row that opens another), and when a key last did.
Offset? _pointer;
DateTime _pointerAt = DateTime(0), _keyAt = DateTime(0);

/// Put round the window once: notes where clicks happen, and takes over showAppSheet.
class DesktopSheets extends StatefulWidget {
  const DesktopSheets({super.key, required this.child});
  final Widget child;
  @override
  State<DesktopSheets> createState() => _DesktopSheetsState();
}

class _DesktopSheetsState extends State<DesktopSheets> {
  @override
  void initState() {
    super.initState();
    sheetOpener = openDesktopSheet;
    HardwareKeyboard.instance.addHandler(_onKey);
    // every click in the window, the ones on a menu included (menus are above this widget, so a Listener here
    // wouldn't see them)
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    super.dispose();
  }

  bool _onKey(KeyEvent e) {
    if (e is KeyDownEvent) _keyAt = DateTime.now();
    return false; // only noted: the key goes on to whoever it was for
  }

  void _onPointer(PointerEvent e) {
    if (e is! PointerDownEvent) return;
    _pointer = e.position;
    _pointerAt = DateTime.now();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Where a menu opens: at the click that opened it; opened from the keyboard, under the focused button.
Offset? _menuAnchor() {
  final since = DateTime.now().difference(_pointerAt);
  // a menu that follows a click after a wait (the playlists of "Add to playlist ›", once the server has listed
  // them) still opens at that click, unless a key was pressed since
  if (since < const Duration(seconds: 1) || (since < const Duration(seconds: 8) && _keyAt.isBefore(_pointerAt))) {
    return _pointer;
  }
  final box = FocusManager.instance.primaryFocus?.context?.findRenderObject();
  if (box is RenderBox && box.attached && box.hasSize) return box.localToGlobal(box.size.bottomLeft(Offset.zero));
  return null; // the middle of the window
}

Future<Object?> openDesktopSheet(
  BuildContext context,
  WidgetBuilder builder, {
  required bool menu,
  bool dismissible = true,
}) {
  if (!menu) {
    return showDialog<Object>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: dismissible,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 520, maxHeight: MediaQuery.sizeOf(ctx).height * 0.85),
          child: Padding(padding: const EdgeInsets.only(top: 12), child: builder(ctx)),
        ),
      ),
    );
  }
  final at = _menuAnchor();
  return showGeneralDialog<Object>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: 'Close the menu',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 90),
    transitionBuilder: (ctx, a, _, child) => FadeTransition(opacity: a, child: child),
    pageBuilder: (ctx, _, _) => CustomSingleChildLayout(
      delegate: MenuLayout(at),
      child: Material(
        color: Theme.of(ctx).colorScheme.surfaceContainerHigh,
        elevation: 8,
        shadowColor: Colors.black54,
        borderRadius: BorderRadius.circular(AppLook.of(ctx).r(12)),
        clipBehavior: Clip.antiAlias,
        // rows for a mouse, not a finger
        child: ListTileTheme(
          data: ListTileTheme.of(ctx).copyWith(
            dense: true,
            visualDensity: const VisualDensity(vertical: -2),
            minVerticalPadding: 6,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14),
            horizontalTitleGap: 12,
            minLeadingWidth: 20,
          ),
          child: IconTheme.merge(
            data: const IconThemeData(size: 20),
            child: MediaQuery.removePadding(context: ctx, removeTop: true, removeBottom: true, child: builder(ctx)),
          ),
        ),
      ),
    ),
  );
}

/// A menu by the pointer: to its right and below; flipped to its left when there's no room on the right, and
/// moved up to stay inside the window. 340 px wide at most (at 300 a row's description, "This song, then songs
/// like it, without end", left its last word alone on a second line).
class MenuLayout extends SingleChildLayoutDelegate {
  MenuLayout(this.at);
  final Offset? at;
  static const margin = 8.0, width = 340.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(Size(width, constraints.maxHeight - 2 * margin));

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final p = at;
    if (p == null) return Offset((size.width - childSize.width) / 2, (size.height - childSize.height) / 2);
    var x = p.dx;
    if (x + childSize.width > size.width - margin) x = p.dx - childSize.width;
    final y = p.dy + childSize.height > size.height - margin ? size.height - margin - childSize.height : p.dy;
    return Offset(x.clamp(margin, size.width - margin - childSize.width), y.clamp(margin, size.height));
  }

  @override
  bool shouldRelayout(MenuLayout old) => old.at != at;
}
