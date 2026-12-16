import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:encore_core/data/library.dart';
import 'package:encore_core/data/local_files.dart' show isLocalFileId;
import 'package:encore_core/data/models.dart';
import 'package:encore_core/playback/handler.dart';
import 'package:encore_core/ui/screens/radio.dart' show openSongRadio;

/// Song radio from what's playing, the desktop's way to it (the phone has a button in its player): a button in
/// the player bar, one in the Now playing panel, and Ctrl+Shift+R. A song's own menu has "Song radio" too.

/// The song a click would open the radio of: the radio that's playing, else the playing song when a radio can
/// be made from it (a song of your server's library, with the server in reach: not a podcast, an internet
/// radio station, a file on this computer or a song you don't have). Null: no button.
Song? radioSongNow({required bool online}) {
  final h = audioHandler;
  if (h.radioStation != null) return null;
  final on = h.radioSeed;
  if (on != null) return on;
  final s = h.currentSong;
  if (s == null || !online || s.isLookup || isPodcastId(s.id) || isLocalFileId(s.id)) return null;
  return s;
}

/// Opens the playing radio's page, or starts a radio from the playing song and opens its page.
void openRadioNow(BuildContext context, WidgetRef ref) {
  final s = radioSongNow(online: ref.read(repoProvider).online);
  if (s != null) openSongRadio(context, s);
}
