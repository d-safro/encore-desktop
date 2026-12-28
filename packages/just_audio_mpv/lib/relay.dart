import 'dart:async';
import 'dart:io';
import 'dart:math';

/// Whether a connection failed because the server's certificate isn't one this computer trusts for that name.
bool refusesCertificate(Object error) => error is TlsException && '$error'.contains('CERTIFICATE_VERIFY_FAILED');

/// Songs from an https server, for an mpv that can't tell whether the server is really yours: the one for Windows
/// can't ask Windows which certificates to trust. mpv gets a song's address on this computer, and the app, whose
/// connections Windows does check, fetches the song and passes it on as it comes.
class SecureRelay {
  SecureRelay._(this._server, this._client, this._untrusted) {
    _server.listen((r) => _answer(r).ignore(), onError: (_) {});
  }

  /// [untrusted] hears of each server whose certificate wasn't accepted.
  static Future<SecureRelay> start({HttpClient? client, void Function(String host)? untrusted}) async => SecureRelay._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0), (client ?? HttpClient())..autoUncompress = false, untrusted);

  final HttpServer _server;
  final HttpClient _client;
  final void Function(String host)? _untrusted;

  // the songs by a number: the real addresses have the login in them, and mpv writes addresses in its log
  final _songs = <int, Uri>{};
  var _next = 0;
  // other programs on this computer can reach the port, but don't know this
  final _key = [for (var i = 0; i < 4; i++) Random.secure().nextInt(1 << 32).toRadixString(36)].join();

  /// The address mpv gets for [song], until [forget].
  String address(Uri song) {
    _songs[_next] = song;
    return 'http://127.0.0.1:${_server.port}/$_key/${_next++}';
  }

  void forget(String address) => _songs.remove(int.tryParse(address.split('/').last));

  Future<void> close() async {
    _client.close(force: true);
    await _server.close(force: true);
  }

  Future<void> _answer(HttpRequest r) async {
    final res = r.response;
    final at = r.uri.pathSegments;
    final song = at.length == 2 && at[0] == _key ? _songs[int.tryParse(at[1])] : null;
    if (song == null) {
      res.statusCode = HttpStatus.notFound;
      return res.close();
    }
    final HttpClientResponse from;
    try {
      final ask = await _client.openUrl(r.method, song);
      for (final h in const ['range', 'user-agent', 'accept', 'icy-metadata']) {
        final v = r.headers.value(h);
        if (v != null) ask.headers.set(h, v);
      }
      ask.headers.set(HttpHeaders.acceptEncodingHeader, 'identity'); // (Dart asks for gzip by itself, mpv doesn't)
      from = await ask.close();
    } catch (e) {
      if (refusesCertificate(e)) _untrusted?.call(song.host);
      res.statusCode = HttpStatus.badGateway;
      return res.close();
    }
    res.statusCode = from.statusCode;
    from.headers.forEach((name, values) {
      if (name.startsWith('content-') || name.startsWith('icy-') || name == 'accept-ranges') res.headers.set(name, values);
    });
    res.contentLength = from.contentLength;
    // (a song that breaks off is broken off here too, so mpv asks for the rest; one mpv has left is no longer fetched)
    await res.addStream(from);
    await res.close();
  }
}
