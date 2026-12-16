// The bell at the right end of the window's top bar: what's new since you last looked. New releases from the
// artists you follow and new episodes of your podcasts, the same things Encore sends system notifications
// about, kept in one place for when the notification has gone by.
import 'package:encore_core/core/appearance.dart';
import 'package:encore_core/core/settings.dart' show prefs;
import 'package:encore_core/data/follows.dart';
import 'package:encore_core/data/models.dart';
import 'package:encore_core/ui/screens/podcasts.dart' show newestEpisodesProvider;
import 'package:encore_core/ui/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

/// One line of the list.
class Notice {
  const Notice({
    required this.key,
    required this.title,
    required this.body,
    required this.route,
    required this.when,
    this.cover = '',
    this.artist = '',
    this.album = '',
    this.episode = false,
  });

  /// What it is, for remembering that you've seen it.
  final String key;
  final String title, body, route, cover, artist, album;
  final DateTime when;
  final bool episode;
}

/// How long something stays in the list, and how many it holds at most.
const noticeDays = 45, noticesKept = 30;

/// What's new, newest first: releases that are out (not the announced ones) and episodes you haven't played,
/// from the last [noticeDays] days.
List<Notice> noticesFrom({
  required List<Release> releases,
  required List<PodcastEpisode> episodes,
  required DateTime now,
}) {
  final from = now.subtract(const Duration(days: noticeDays));
  final out = <Notice>[
    for (final r in releases)
      if (r.when case final day? when !r.upcoming(now) && day.isAfter(from))
        Notice(
          key: 'release:${r.key}',
          title: 'New from ${r.artist}',
          body: '${r.title} · ${switch (r.type) {
            'ep' => 'EP',
            'single' => 'Single',
            _ => 'Album',
          }}',
          route: r.route,
          when: day,
          cover: r.cover,
          artist: r.artist,
          album: r.title,
        ),
    for (final e in episodes)
      if (e.published case final day? when !e.played && day.isAfter(from) && e.channelId.isNotEmpty)
        Notice(
          key: 'episode:${e.id}',
          title: e.show.isEmpty ? 'New episode' : e.show,
          body: e.title,
          route: '/podcast/${e.channelId}',
          when: day,
          cover: e.coverArt,
          episode: true,
        ),
  ];
  out.sort((a, b) => b.when.compareTo(a.when));
  return out.take(noticesKept).toList();
}

/// "Today", "Yesterday", "5 days ago", "3 weeks ago".
String noticeAge(DateTime when, DateTime now) {
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(when.year, when.month, when.day)).inDays;
  if (days <= 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (days < 14) return '$days days ago';
  return '${days ~/ 7} weeks ago';
}

/// The clock the list goes by (tests set it).
DateTime Function() noticesNow = DateTime.now;

const _seenKey = 'noticesSeen';

/// The notices you've already had in front of you (their keys).
Set<String> seenNotices() => {...?prefs.getStringList(_seenKey)};

/// Remembers these as seen. Only what's still in the list is kept, so the note doesn't grow for ever.
Future<void> markNoticesSeen(List<Notice> shown) =>
    prefs.setStringList(_seenKey, [for (final n in shown) n.key]);

final _noticesProvider = Provider.autoDispose<List<Notice>>((ref) {
  return noticesFrom(
    releases: ref.watch(releasesProvider),
    episodes: ref.watch(newestEpisodesProvider).value ?? const [],
    now: noticesNow(),
  );
});

/// The bell, with a dot's worth of number on it while there's something you haven't seen. Opens the list.
class NotificationsButton extends ConsumerStatefulWidget {
  const NotificationsButton({super.key});
  @override
  ConsumerState<NotificationsButton> createState() => _NotificationsButtonState();
}

class _NotificationsButtonState extends ConsumerState<NotificationsButton> {
  // what was new when the list was opened: those lines keep their dot until it's closed
  Set<String> _fresh = const {};

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final notices = ref.watch(_noticesProvider);
    final seen = seenNotices();
    final unseen = notices.where((n) => !seen.contains(n.key)).length;
    return MenuAnchor(
      alignmentOffset: const Offset(-312, 4), // the list hangs under the bell, its right edge with the bell's
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(cs.surfaceContainerHigh),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppLook.of(context).r(14))),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
      ),
      onOpen: () {
        setState(() => _fresh = {for (final n in notices) if (!seen.contains(n.key)) n.key});
        markNoticesSeen(notices);
      },
      onClose: () {
        if (mounted) setState(() => _fresh = const {});
      },
      menuChildren: [_NoticeList(notices: notices, fresh: _fresh)],
      builder: (context, menu, _) => IconButton(
        tooltip: unseen == 0 ? 'Notifications' : 'Notifications · $unseen new',
        icon: Badge.count(
          count: unseen,
          isLabelVisible: unseen > 0,
          backgroundColor: cs.primary,
          textColor: cs.onPrimary,
          child: Icon(
            menu.isOpen ? Icons.notifications_rounded : Icons.notifications_none_rounded,
            size: 22,
            color: menu.isOpen ? cs.primary : cs.onSurfaceVariant,
          ),
        ),
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
      ),
    );
  }
}

class _NoticeList extends StatelessWidget {
  const _NoticeList({required this.notices, required this.fresh});
  final List<Notice> notices;
  final Set<String> fresh;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final now = noticesNow();
    return SizedBox(
      width: 360,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
            child: Row(
              children: [
                Expanded(child: Text('Notifications', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
                TextButton(
                  onPressed: () {
                    MenuController.maybeOf(context)?.close();
                    context.push('/following');
                  },
                  child: const Text('Following'),
                ),
              ],
            ),
          ),
          if (notices.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 28),
              child: Column(
                children: [
                  Icon(Icons.notifications_none_rounded, size: 32, color: cs.onSurfaceVariant),
                  const SizedBox(height: 8),
                  Text('Nothing new', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(
                    'New releases from artists you follow and new episodes of your podcasts show up here.',
                    textAlign: TextAlign.center,
                    style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 440),
              // (a column in a scroll view: the menu measures what's in it, which a lazy list can't answer)
              child: SingleChildScrollView(
                primary: false, // its own scrolling, not the page's under the menu
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(children: [
                  for (final n in notices)
                    InkWell(
                      onTap: () {
                        MenuController.maybeOf(context)?.close();
                        context.push(n.route);
                      },
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: Row(
                          children: [
                            Cover(
                              n.cover,
                              size: 44,
                              radius: 8,
                              icon: n.episode ? Icons.podcasts_rounded : Icons.album_outlined,
                              artist: n.artist,
                              album: n.album,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    n.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  Text(
                                    n.body,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                                  ),
                                  Text(
                                    noticeAge(n.when, now),
                                    style: t.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            if (fresh.contains(n.key))
                              Padding(
                                padding: const EdgeInsets.only(left: 8),
                                child: Semantics(
                                  label: 'New',
                                  child: Container(
                                    width: 8,
                                    height: 8,
                                    decoration: BoxDecoration(color: cs.primary, shape: BoxShape.circle),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ]),
              ),
            ),
        ],
      ),
    );
  }
}
