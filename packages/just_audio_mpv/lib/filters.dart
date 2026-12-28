import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart';
// ignore: implementation_imports
import 'package:media_kit/src/player/native/core/native_library.dart';

/// The sound filters Encore uses, by libavfilter's names; rubberband (the pitch) is mpv's own.
const _wanted = ['equalizer', 'silenceremove', 'volume', 'asetnsamples', 'astats', 'aresample'];

/// Asks this computer's mpv which of the filters Encore uses it has. Builds differ (the one for Windows has little
/// more than the equalizer), and a missing filter leaves a song with no sound at all: mpv only looks for what's inside
/// "lavfi=[…]" when the song starts. Asked for by its own name it refuses at once.
///
/// An mpv of its own is asked, never one with music in it, and it's gone again before the first player is made: the
/// first mpv in a program is the one that hears FFmpeg's errors.
Set<String> findFilters([List<String> wanted = _wanted]) {
  final mpv = MPV(DynamicLibrary.open(NativeLibrary.path));
  final ctx = mpv.mpv_create();
  if (ctx == nullptr) throw StateError('no mpv');
  try {
    if (mpv.mpv_initialize(ctx) < 0) throw StateError('mpv did not start');
    return using((memory) {
      final af = 'af'.toNativeUtf8(allocator: memory).cast<Int8>();
      bool takes(String filter) =>
          mpv.mpv_set_property_string(ctx, af, filter.toNativeUtf8(allocator: memory).cast()) >= 0;
      return {
        for (final f in wanted)
          if (takes('lavfi-$f')) f,
        // libavfilter has a rubberband too, with other options: that one would take any option here, and fail later
        if (takes('rubberband=pitch-scale=1') && !takes('rubberband=not-an-option=1')) 'rubberband',
      };
    });
  } finally {
    mpv.mpv_terminate_destroy(ctx);
  }
}
