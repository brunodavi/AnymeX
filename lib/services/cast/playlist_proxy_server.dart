import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Fonte já resolvida para um episódio da playlist.
class ResolvedPlaylistSource {
  final String url;
  final Map<String, String>? headers;
  final String title;
  final bool isHls;

  /// URL de uma legenda externa (quando o servidor não a embute no HLS).
  final String? subtitleUrl;
  final String? subtitleLabel;

  /// Conteúdo da legenda já traduzida, quando a tradução está ativa.
  final String? translatedSubtitle;

  const ResolvedPlaylistSource({
    required this.url,
    required this.headers,
    required this.title,
    required this.isHls,
    this.subtitleUrl,
    this.subtitleLabel,
    this.translatedSubtitle,
  });
}

/// Servidor HTTP local usado pelos arquivos `.strm` da playlist.
///
/// Cada episódio tem uma URL estável (`/anymex/{id}/stream`). A fonte real
/// (link da extensão, headers e faixas) só é buscada quando o Jellyfin/Emby
/// abre o arquivo, e pode ser refeita se a busca falhar.
class PlaylistProxyServer {
  static final PlaylistProxyServer instance = PlaylistProxyServer._();
  PlaylistProxyServer._();

  HttpServer? _server;
  String _host = '127.0.0.1';
  int _port = 0;

  final Map<int, ResolvedPlaylistSource> _cache = {};
  final Map<int, Future<ResolvedPlaylistSource>> _pending = {};

  Future<ResolvedPlaylistSource> Function(int index, {bool forceRefresh})?
      resolver;

  /// Filtros opcionais por label (substring, case-insensitive). Vazios = todos.
  String audioFilter = '';
  String subtitleFilter = '';

  String get baseUrl => 'http://$_host:$_port';
  bool get isRunning => _server != null;

  void configure({
    required Future<ResolvedPlaylistSource> Function(int index,
            {bool forceRefresh})
        resolver,
    String audioFilter = '',
    String subtitleFilter = '',
  }) {
    this.resolver = resolver;
    this.audioFilter = audioFilter.trim().toLowerCase();
    this.subtitleFilter = subtitleFilter.trim().toLowerCase();
    _cache.clear();
  }

  Future<String?> start() async {
    if (_server != null) return baseUrl;
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
      _port = _server!.port;
      _host = await _resolveLocalIp();
      _server!.listen(
        (request) => _handleRequest(request),
        onError: (_) {},
      );
      return baseUrl;
    } catch (_) {
      _server = null;
      return null;
    }
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    _cache.clear();
    _pending.clear();
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
  }

  void invalidate(int index) => _cache.remove(index);

  Future<ResolvedPlaylistSource> _sourceFor(int index) async {
    final cached = _cache[index];
    if (cached != null) return cached;
    final pending = _pending[index];
    if (pending != null) return pending;

    final resolve = resolver;
    if (resolve == null) {
      throw const HttpException('Playlist resolver is not configured');
    }

    final future = _resolveWithFallback(resolve, index);
    _pending[index] = future;
    try {
      final source = await future;
      _cache[index] = source;
      return source;
    } finally {
      _pending.remove(index);
    }
  }

  Future<ResolvedPlaylistSource> _resolveWithFallback(
    Future<ResolvedPlaylistSource> Function(int index, {bool forceRefresh})
        resolve,
    int index,
  ) async {
    try {
      return await resolve(index);
    } catch (_) {
      // Link expirado: recarrega a lista de episódios e tenta uma segunda vez.
      return resolve(index, forceRefresh: true);
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      final segments = request.uri.pathSegments;
      if (segments.length < 3 || segments[0] != 'anymex') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }

      final index = int.tryParse(segments[1]);
      if (index == null || index < 0) {
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        return;
      }

      if (segments[2] == 'stream') {
        await _serveStreamRedirect(request, index);
      } else if (segments[2] == 'master.m3u8') {
        await _serveMaster(request, index);
      } else if (segments[2] == 'variant.m3u8') {
        await _serveVariant(request, index);
      } else if (segments[2] == 'video') {
        await _serveVideo(request, index);
      } else if (segments[2] == 'subtitles.vtt') {
        await _serveSubtitles(request, index);
      } else {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      }
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _serveStreamRedirect(HttpRequest request, int index) async {
    final source = await _sourceFor(index);
    final target = source.isHls
        ? '$baseUrl/anymex/$index/master.m3u8'
        : '$baseUrl/anymex/$index/video';
    request.response.statusCode = HttpStatus.found;
    request.response.headers.set('Location', target);
    await request.response.close();
  }

  Future<void> _serveMaster(HttpRequest request, int index) async {
    final source = await _sourceFor(index);
    final body = await _fetchText(source.url, source.headers);
    final baseUri = Uri.parse(source.url);
    final output = <String>[];
    var hasAnymexSubtitles = false;

    final lines = body.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final rawLine = lines[i];
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#EXT-X-MEDIA:')) {
        final typeMatch = RegExp(r'TYPE=([A-Z]+)').firstMatch(line);
        final nameMatch = RegExp(r'NAME="([^"]*)"').firstMatch(line);
        final type = typeMatch?.group(1) ?? '';
        final name = nameMatch?.group(1) ?? '';

        if (type == 'AUDIO' &&
            audioFilter.isNotEmpty &&
            !name.toLowerCase().contains(audioFilter)) {
          continue;
        }
        if (type == 'SUBTITLES' && subtitleFilter.isNotEmpty) {
          if (!name.toLowerCase().contains(subtitleFilter)) continue;
        }

        final uriMatch = RegExp(r'URI="([^"]+)"').firstMatch(line);
        if (uriMatch != null) {
          final resolved = baseUri.resolve(uriMatch.group(1)!).toString();
          output.add(line.replaceFirst(
            'URI="${uriMatch.group(1)}"',
            'URI="$baseUrl/anymex/$index/segment?url=${Uri.encodeComponent(resolved)}"',
          ));
          continue;
        }
        output.add(line);
        continue;
      }

      if (line.startsWith('#EXTM3U')) {
        output.add(line);
        final label = source.translatedSubtitle != null
            ? '${source.subtitleLabel ?? 'Subtitle'} (translated)'
            : source.subtitleLabel;
        final hasSubtitleSource = source.translatedSubtitle != null ||
            (source.subtitleUrl?.isNotEmpty ?? false);
        if (hasSubtitleSource &&
            !hasAnymexSubtitles &&
            (subtitleFilter.isEmpty ||
                (label ?? '').toLowerCase().contains(subtitleFilter))) {
          output.add(
            '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="anymex-subs",'
            'NAME="$label",DEFAULT=YES,AUTOSELECT=YES,FORCED=NO,'
            'URI="$baseUrl/anymex/$index/subtitles.vtt"',
          );
          hasAnymexSubtitles = true;
        }
        continue;
      }

      if (line.startsWith('#EXT-X-STREAM-INF')) {
        var streamInf = line;
        if (hasAnymexSubtitles && !streamInf.contains('SUBTITLES=')) {
          streamInf = '$streamInf,SUBTITLES="anymex-subs"';
        }
        output.add(streamInf);
        // A linha seguinte é a URI da variante: reescreve e pula.
        if (i + 1 < lines.length) {
          final next = lines[i + 1].trim();
          if (next.isNotEmpty && !next.startsWith('#')) {
            final resolved = baseUri.resolve(next).toString();
            output.add(
              '$baseUrl/anymex/$index/variant.m3u8?id=$index&'
              'url=${Uri.encodeComponent(resolved)}',
            );
            i++;
          }
        }
        continue;
      }

      if (!line.startsWith('#')) {
        final resolved = baseUri.resolve(line).toString();
        output.add(
          '$baseUrl/anymex/$index/variant.m3u8?id=$index&url=${Uri.encodeComponent(resolved)}',
        );
        continue;
      }

      output.add(line);
    }

    request.response.statusCode = HttpStatus.ok;
    request.response.headers.contentType =
        ContentType('application', 'vnd.apple.mpegurl', charset: 'utf-8');
    request.response.write(output.join('\n'));
    await request.response.close();
  }

  Future<void> _serveVariant(HttpRequest request, int index) async {
    final targetUrl = request.uri.queryParameters['url'];
    if (targetUrl == null) {
      request.response.statusCode = HttpStatus.badRequest;
      await request.response.close();
      return;
    }
    final source = await _sourceFor(index);
    final body = await _fetchText(targetUrl, source.headers);
    final baseUri = Uri.parse(targetUrl);
    final output = <String>[];

    for (final rawLine in body.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#EXT-X-KEY:')) {
        final uriMatch = RegExp(r'URI="([^"]+)"').firstMatch(line);
        if (uriMatch != null) {
          final resolved = baseUri.resolve(uriMatch.group(1)!).toString();
          output.add(line.replaceFirst(
            'URI="${uriMatch.group(1)}"',
            'URI="$baseUrl/anymex/$index/segment?url=${Uri.encodeComponent(resolved)}"',
          ));
          continue;
        }
      }

      if (!line.startsWith('#')) {
        final resolved = baseUri.resolve(line).toString();
        output.add(
          '$baseUrl/anymex/$index/segment?url=${Uri.encodeComponent(resolved)}',
        );
        continue;
      }
      output.add(line);
    }

    request.response.statusCode = HttpStatus.ok;
    request.response.headers.contentType =
        ContentType('application', 'vnd.apple.mpegurl', charset: 'utf-8');
    request.response.write(output.join('\n'));
    await request.response.close();
  }

  Future<void> _serveVideo(HttpRequest request, int index) async {
    final source = await _sourceFor(index);
    await _proxyBytes(request, source.url, source.headers);
  }

  Future<void> _serveSubtitles(HttpRequest request, int index) async {
    final source = await _sourceFor(index);
    final translated = source.translatedSubtitle;
    final String raw;
    if (translated != null) {
      raw = translated;
    } else {
      final targetUrl = source.subtitleUrl;
      if (targetUrl == null || targetUrl.isEmpty) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      raw = await _fetchText(targetUrl, source.headers);
    }

    if (raw.isEmpty) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    request.response.statusCode = HttpStatus.ok;
    request.response.headers.contentType = ContentType('text', 'vtt', charset: 'utf-8');
    request.response.write(_toVtt(raw));
    await request.response.close();
  }

  Future<String> _fetchText(String url, Map<String, String>? headers) async {
    final reqHeaders = <String, String>{
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)',
      if (headers != null) ...headers,
    };
    final response = await http
        .get(Uri.parse(url), headers: reqHeaders)
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode} for $url');
    }
    return response.body;
  }

  Future<void> _proxyBytes(
    HttpRequest request,
    String url,
    Map<String, String>? headers,
  ) async {
    final reqHeaders = <String, String>{
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)',
      if (headers != null) ...headers,
    };
    final range = request.headers.value('range');
    if (range != null && range.isNotEmpty) reqHeaders['range'] = range;

    final client = http.Client();
    try {
      final upstreamRequest = http.Request(request.method, Uri.parse(url));
      upstreamRequest.headers.addAll(reqHeaders);
      final upstream = await client.send(upstreamRequest);

      request.response.statusCode = upstream.statusCode;
      upstream.headers.forEach((key, value) {
        final lower = key.toLowerCase();
        if (lower != 'transfer-encoding' &&
            lower != 'content-length' &&
            lower != 'access-control-allow-origin') {
          request.response.headers.set(key, value);
        }
      });
      request.response.headers.set('Accept-Ranges', 'bytes');

      if (request.method == 'HEAD') {
        await request.response.close();
        return;
      }
      await upstream.stream.pipe(request.response);
    } finally {
      client.close();
    }
  }

  String _toVtt(String raw) {
    var text = raw.trim();
    if (text.startsWith('WEBVTT')) return text;
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    text = text.replaceAllMapped(
      RegExp(r'(\d{2}:\d{2}:\d{2}),(\d{3})'),
      (m) => '${m.group(1)}.${m.group(2)}',
    );
    return 'WEBVTT\n\n$text';
  }

  Future<String> _resolveLocalIp() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLinkLocal: false,
    );
    for (final interface in interfaces) {
      final name = interface.name.toLowerCase();
      if (name.contains('wlan') ||
          name.contains('eth') ||
          name.contains('ap') ||
          name.contains('rndis')) {
        for (final address in interface.addresses) {
          if (!address.isLoopback) return address.address;
        }
      }
    }
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        if (!address.isLoopback) return address.address;
      }
    }
    return '127.0.0.1';
  }
}
