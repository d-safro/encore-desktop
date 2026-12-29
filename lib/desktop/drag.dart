import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore_core/data/account.dart';
import 'package:encore_core/data/library.dart';
import 'package:encore_core/data/local_files.dart' show isLocalFileId;
import 'package:encore_core/data/models.dart';
import 'package:encore_core/playback/handler.dart';
import 'package:encore_core/ui/actions.dart';
import 'package:encore_core/ui/state.dart';
import 'package:encore_core/ui/widgets.dart' show nSongs;

/// Desktop drag and drop: drag songs from any list onto the queue panel, Liked songs, or a playlist in the
/// sidebar.

/// What is being dragged.
class SongDrag {
  const SongDrag(this.songs);
  final List<Song> songs;
  String get label => songs.length == 1 ? songs.first.title : nSongs(songs.length);
}

/// Makes [child] draggable as [songs] (a small label follows the mouse).
Widget songDragSource({required List<Song> songs, required Widget child}) => Draggable<SongDrag>(
  data: SongDrag(songs),
  dragAnchorStrategy: pointerDragAnchorStrategy,
  feedback: _DragLabel(SongDrag(songs)),
  child: child,
);

class _DragLabel extends StatelessWidget {
  const _DragLabel(this.drag);
  final SongDrag drag;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Transform.translate(
      offset: const Offset(12, 8),
      child: Material(
        color: cs.primaryContainer,
        elevation: 6,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.music_note_rounded, size: 16, color: cs.onPrimaryContainer),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: Text(
                  drag.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: cs.onPrimaryContainer, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A place songs can be dropped: [child] is outlined while songs hover over it.
class SongDropTarget extends StatelessWidget {
  const SongDropTarget({super.key, required this.onDrop, required this.child, this.radius = 10});
  final Future<void> Function(List<Song> songs) onDrop;
  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) => DragTarget<SongDrag>(
    onAcceptWithDetails: (d) => onDrop(d.data.songs),
    builder: (ctx, candidates, _) {
      if (candidates.isEmpty) return child;
      final cs = Theme.of(ctx).colorScheme;
      return DecoratedBox(
        decoration: BoxDecoration(
          color: cs.primary.withValues(alpha: 0.12),
          border: Border.all(color: cs.primary, width: 2),
          borderRadius: BorderRadius.circular(radius),
        ),
        child: child,
      );
    },
  );
}

/// The songs of a drop the server can take: not files that are only on this computer, which it never hears of. [no]
/// says what can't be done with those, when there's nothing else.
List<Song> _forServer(BuildContext context, List<Song> songs, String no) {
  final own = songs.where((s) => !isLocalFileId(s.id)).toList();
  if (own.isEmpty && songs.isNotEmpty) {
    toast(context, songs.length == 1 ? "A file on this computer can't be $no" : "Files on this computer can't be $no");
  }
  return own;
}

/// Dropped on a playlist: add the songs to it on the server.
Future<void> dropOnPlaylist(BuildContext context, WidgetRef ref, String id, String name, List<Song> songs) async {
  final c = ref.read(clientProvider);
  if (c == null) return;
  final own = _forServer(context, songs, 'added to a playlist on your server');
  final mine = own.where((s) => !s.isLookup).toList();
  if (mine.isEmpty) return;
  try {
    await c.updatePlaylist(id, add: [for (final s in mine) s.id]);
    ref.invalidate(playlistProvider(id));
    ref.invalidate(playlistsProvider);
    final rest = own.length < songs.length ? " (files on this computer can't be added)" : '';
    if (context.mounted) toast(context, 'Added ${SongDrag(mine).label} to $name$rest');
  } catch (e) {
    if (context.mounted) toast(context, "Couldn't add: $e");
  }
}

/// Dropped on Liked songs: heart the ones that aren't yet.
Future<void> dropOnLiked(BuildContext context, WidgetRef ref, List<Song> songs) async {
  final hearts = ref.read(heartsProvider);
  final todo = _forServer(context, songs, 'liked on your server').where((s) => !s.isLookup && !(hearts[s.id] ?? s.starred)).toList();
  for (final s in todo) {
    if (!context.mounted) return;
    await toggleStarSong(context, ref, s);
  }
  if (!context.mounted) return;
  // (one that couldn't be liked has said so already)
  final now = ref.read(heartsProvider);
  final done = todo.where((s) => now[s.id] == true).toList();
  if (done.isEmpty) return;
  final not = todo.where((s) => now[s.id] != true).toList();
  toast(context, 'Liked ${SongDrag(done).label}${not.isEmpty ? '' : ', but not ${SongDrag(not).label}'}');
}

/// Dropped on the queue: they play after everything else.
Future<void> dropOnQueue(BuildContext context, List<Song> songs) async {
  // (only what the queue takes: not songs you don't have, nor, offline, songs that aren't downloaded)
  final add = songs.where((s) => !s.isLookup && audioHandler.usable(s)).toList();
  if (add.isEmpty) return;
  await audioHandler.addLast(add);
  if (context.mounted) toast(context, 'Added ${SongDrag(add).label} to the queue');
}
