import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Whether mpv would find a PipeWire sound server on this computer, looked for where PipeWire looks: the socket
/// PIPEWIRE_REMOTE names (else `pipewire-0`), in the user's runtime folder or [systemDir]. In a Flatpak that is only
/// given PulseAudio's socket there is none.
bool pipeWireHere(Map<String, String> environment, {String systemDir = '/run/pipewire'}) {
  var name = environment['PIPEWIRE_REMOTE'] ?? '';
  if (name.isEmpty) name = 'pipewire-0';
  // a list of servers, or a socket that isn't a file: somebody set that on purpose
  if (name.startsWith('[') || name.startsWith('@')) return true;
  final userDir = environment['PIPEWIRE_RUNTIME_DIR'] ?? environment['XDG_RUNTIME_DIR'];
  final places = name.startsWith('/') ? [name] : [if (userDir != null) '$userDir/$name', '$systemDir/$name'];
  return places.any((p) => FileSystemEntity.typeSync(p) != FileSystemEntityType.notFound);
}

/// Keeps mpv away from PipeWire on a Linux computer without a PipeWire server; mpv then uses PulseAudio or ALSA, as
/// it would have anyway. Call it before the first player.
///
/// mpv tries PipeWire first. Without a server it starts PipeWire's thread and stops it again at once, and PipeWire
/// (1.4 to 1.6 at least) can miss that stop when the thread is only just starting: `pw_thread_loop_stop` then waits for
/// ever, the player never plays, and Encore's window freezes when it next asks that player something. A PipeWire that
/// can't find its plugins gives up before it starts a thread.
void avoidPipeWireHang() {
  if (!Platform.isLinux || pipeWireHere(Platform.environment)) return;
  final setenv = DynamicLibrary.process().lookupFunction<Int Function(Pointer<Utf8>, Pointer<Utf8>, Int),
      int Function(Pointer<Utf8>, Pointer<Utf8>, int)>('setenv');
  using((a) => setenv('SPA_PLUGIN_DIR'.toNativeUtf8(allocator: a), '/nonexistent'.toNativeUtf8(allocator: a), 1));
}
