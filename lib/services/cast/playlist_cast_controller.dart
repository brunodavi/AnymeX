import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/database/data_keys/keys.dart';
import 'package:anymex/database/isar_models/episode.dart';
import 'package:anymex/database/isar_models/track.dart' as track_model;
import 'package:anymex/database/isar_models/video.dart' as hive;
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/services/cast/playlist_proxy_server.dart';
import 'package:anymex/utils/background_service_handler.dart';
import 'package:anymex/utils/logger.dart';
import 'package:anymex/utils/subtitle_translator.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    as bridge;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Publica uma playlist de episódios no Jellyfin/Emby usando arquivos `.strm`.
///
/// Os `.strm` apontam para o [PlaylistProxyServer] do celular, que resolve o
/// link real da extensão somente quando o servidor abre o episódio. Assim o
/// transcode continua sendo feito pelo Jellyfin/Emby, sem FFmpeg no app.
class PlaylistCastController extends GetxController {
  static PlaylistCastController get instance {
    if (!Get.isRegistered<PlaylistCastController>()) {
      return Get.put(PlaylistCastController(), permanent: true);
    }
    return Get.find<PlaylistCastController>();
  }

  final RxBool isRunning = false.obs;
  final RxBool isWorking = false.obs;
  final RxString status = ''.obs;
  final RxnString lastError = RxnString();
  final RxInt publishedCount = 0.obs;

  // Configuração persistida (usada pelo diálogo e pelas settings).
  String get serverUrl => PlaylistCastKeys.serverUrl.get<String>('') ?? '';
  set serverUrl(String value) =>
      PlaylistCastKeys.serverUrl.set(value.trim().replaceAll(RegExp(r'/+$'), ''));

  String get apiKey => PlaylistCastKeys.apiKey.get<String>('') ?? '';
  set apiKey(String value) => PlaylistCastKeys.apiKey.set(value.trim());

  String get userId => PlaylistCastKeys.userId.get<String>('') ?? '';
  set userId(String value) => PlaylistCastKeys.userId.set(value.trim());

  String get provider => PlaylistCastKeys.provider.get<String>('jellyfin') ?? 'jellyfin';
  set provider(String value) => PlaylistCastKeys.provider.set(value);

  String get playlistName =>
      PlaylistCastKeys.playlistName.get<String>('AnymeX') ?? 'AnymeX';
  set playlistName(String value) => PlaylistCastKeys.playlistName.set(value.trim());

  String get audioFilter => PlaylistCastKeys.audioFilter.get<String>('') ?? '';
  set audioFilter(String value) => PlaylistCastKeys.audioFilter.set(value.trim());

  String get subtitleFilter =>
      PlaylistCastKeys.subtitleFilter.get<String>('') ?? '';
  set subtitleFilter(String value) =>
      PlaylistCastKeys.subtitleFilter.set(value.trim());

  bool get translateSubtitles =>
      PlaylistCastKeys.translateSubtitles.get<bool>(false) ?? false;
  set translateSubtitles(bool value) =>
      PlaylistCastKeys.translateSubtitles.set(value);

  String get translateLanguage =>
      PlaylistCastKeys.translateLanguage.get<String>('pt') ?? 'pt';
  set translateLanguage(String value) =>
      PlaylistCastKeys.translateLanguage.set(value);

  List<Episode> _episodes = <Episode>[];
  Media? _media;
  Future<List<Episode>> Function()? _refreshEpisodes;
  Directory? _outputDir;
  String? _playlistId;
  String _sessionId = '';
  ReceivePort? _stopPort;
  final Map<String, String> _translatedCache = <String, String>{};
  final http.Client _apiClient = http.Client();

  @override
  void onInit() {
    super.onInit();
    _listenForNotificationStop();
  }

  @override
  void onClose() {
    _apiClient.close();
    _stopPort?.close();
    _stopPort = null;
    super.onClose();
  }

  void _listenForNotificationStop() {
    _stopPort = ReceivePort();
    IsolateNameServer.removePortNameMapping('anymex_playlist_port');
    IsolateNameServer.registerPortWithName(
      _stopPort!.sendPort,
      'anymex_playlist_port',
    );
    _stopPort!.listen((message) {
      if (message == 'stop') stop();
    });
  }

  Future<bool> publish({
    required List<Episode> episodes,
    required Media media,
    Future<List<Episode>> Function()? refreshEpisodes,
  }) async {
    if (episodes.isEmpty) {
      lastError.value = 'No episodes available to publish.';
      return false;
    }
    if (serverUrl.isEmpty || apiKey.isEmpty) {
      lastError.value = 'Configure the Jellyfin/Emby URL and API key first.';
      return false;
    }

    isWorking.value = true;
    lastError.value = null;
    status.value = 'Preparing playlist...';
    _episodes = List<Episode>.from(episodes)
      ..sort((a, b) => _compareEpisodes(a, b));
    _media = media;
    _refreshEpisodes = refreshEpisodes;

    try {
      PlaylistProxyServer.instance.configure(
        resolver: _resolveSource,
        audioFilter: audioFilter,
        subtitleFilter: subtitleFilter,
      );
      final baseUrl = await PlaylistProxyServer.instance.start();
      if (baseUrl == null) {
        throw const HttpException('Could not start the local proxy');
      }

      _sessionId = 'AnymexCast${DateTime.now().millisecondsSinceEpoch}';
      _outputDir = await _prepareOutputDirectory(_sessionId);
      await _writeStrmFiles(_outputDir!, baseUrl);
      publishedCount.value = _episodes.length;

      status.value = 'Refreshing media library...';
      await _request('POST', 'Library/Refresh');

      status.value = 'Creating playlist...';
      final itemIds = await _findItemIds(_outputDir!);
      if (itemIds.isEmpty) {
        throw const HttpException(
          'The server did not import the .strm files. '
          'Check that the download folder is in a Jellyfin/Emby library.',
        );
      }
      _playlistId = await _createPlaylist();
      if (_playlistId != null) {
        await _request(
          'POST',
          'Playlists/$_playlistId/Items',
          query: {
            'Ids': itemIds.join(','),
            if (userId.isNotEmpty) 'UserId': userId,
          },
        );
      }

      await _updateNotification();
      isRunning.value = true;
      status.value =
          'Playlist published · ${_episodes.length} episodes · $baseUrl';
      Logger.i('[PlaylistCast] published ${itemIds.length} items');
      return true;
    } catch (error) {
      lastError.value = error.toString();
      await stop(clearError: false);
      return false;
    } finally {
      isWorking.value = false;
    }
  }

  Future<void> stop({bool clearError = true}) async {
    await PlaylistProxyServer.instance.stop();
    isRunning.value = false;
    status.value = '';
    publishedCount.value = 0;
    if (clearError) lastError.value = null;

    if (Platform.isAndroid && await FlutterForegroundTask.isRunningService) {
      final hasDownloads = Get.isRegistered<DownloadController>() &&
          Get.find<DownloadController>().activeTasks.isNotEmpty;
      if (!hasDownloads) {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'AnymeX',
          notificationText: 'Servidor de playlist desligado',
        );
        await FlutterForegroundTask.stopService();
      }
    }
  }

  Future<ResolvedPlaylistSource> _resolveSource(
    int index, {
    bool forceRefresh = false,
  }) async {
    if (forceRefresh && _refreshEpisodes != null) {
      final refreshed = await _refreshEpisodes!();
      if (refreshed.isNotEmpty) {
        _episodes = List<Episode>.from(refreshed)
          ..sort((a, b) => _compareEpisodes(a, b));
      }
    }
    if (index >= _episodes.length) {
      throw const HttpException('Episode no longer available');
    }

    final episode = _episodes[index];
    final sourceEpisode = bridge.DEpisode(
      episodeNumber: episode.number,
      url: episode.link,
      sortMap: episode.sortMap.isEmpty ? null : episode.sortMap,
    );
    List<hive.Video> videos;
    try {
      videos = await _fetchVideos(sourceEpisode);
    } catch (error) {
      status.value = 'Erro no episódio ${episode.number}';
      lastError.value = 'Falha ao atualizar o episódio: $error';
      rethrow;
    }
    if (videos.isEmpty) {
      status.value = 'Erro no episódio ${episode.number}';
      lastError.value = 'Nenhum servidor disponível para este episódio.';
      throw HttpException('No server found for episode ${episode.number}');
    }
    final selected = _pickVideo(videos);
    final url = selected.url ?? selected.originalUrl ?? '';
    if (url.isEmpty) {
      throw HttpException('Empty URL for episode ${episode.number}');
    }
    final cleanUrl = url.split('?').first.toLowerCase();
    final isHls = cleanUrl.endsWith('.m3u8') || url.contains('.m3u8');

    track_model.Track? subtitle;
    for (final track in selected.subtitles ?? <track_model.Track>[]) {
      final label = (track.label ?? '').toLowerCase();
      if (subtitleFilter.isEmpty || label.contains(subtitleFilter.toLowerCase())) {
        subtitle = track;
        break;
      }
    }

    String? translated;
    String? subtitleUrl;
    if (translateSubtitles && subtitle?.file != null) {
      translated = await _translateSubtitle(subtitle!.file!);
    }
    subtitleUrl = translated == null ? subtitle?.file : null;

    return ResolvedPlaylistSource(
      url: url,
      headers: selected.headers,
      title: 'Episode ${episode.number}'
          '${episode.title == null || episode.title!.isEmpty ? '' : ' - ${episode.title}'}',
      isHls: isHls,
      subtitleUrl: subtitleUrl,
      subtitleLabel: subtitle?.label,
      translatedSubtitle: translated,
    );
  }

  Future<String?> _translateSubtitle(String url) async {
    final cached = _translatedCache[url];
    if (cached != null) return cached;
    try {
      final headers = <String, String>{
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)',
      };
      final response = await http
          .get(Uri.parse(url), headers: headers)
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return null;
      final translated = await SubtitleTranslator.translateSubtitleToSrt(
        content: response.body,
        targetLang: translateLanguage,
      );
      if (translated != null) _translatedCache[url] = translated;
      return translated;
    } catch (error) {
      Logger.e('[PlaylistCast] subtitle translation failed: $error');
      return null;
    }
  }

  Future<List<hive.Video>> _fetchVideos(bridge.DEpisode episode) async {
    final sourceController = Get.find<SourceController>();
    final source = sourceController.activeSource.value;
    if (source == null) {
      throw const HttpException('Nenhuma fonte ativa selecionada');
    }
    final token =
        'playlist_${DateTime.now().microsecondsSinceEpoch}_${episode.episodeNumber}';
    final params = bridge.SourceParams(cancelToken: token);
    final stream =
        source.methods.getVideoListStream(episode, parameters: params);
    if (stream != null) {
      final videos = <hive.Video>[];
      await for (final video in stream.timeout(const Duration(seconds: 60))) {
        videos.add(hive.Video.fromVideo(video));
      }
      return videos;
    }
    final raw = await source.methods.getVideoList(episode, parameters: params);
    return raw.map((video) => hive.Video.fromVideo(video)).toList();
  }

  hive.Video _pickVideo(List<hive.Video> videos) {
    final sticky = DynamicKeys.stickyServer.get<String?>(_media?.id ?? '') ?? '';
    if (sticky.isNotEmpty) {
      final match = videos.firstWhereOrNull(
        (v) => (v.quality ?? '').toLowerCase() == sticky.toLowerCase(),
      );
      if (match != null) return match;
    }
    return videos.first;
  }

  Future<Directory> _prepareOutputDirectory(String sessionId) async {
    final settings = Get.isRegistered<Settings>()
        ? Get.find<Settings>()
        : Get.put(Settings());
    final configured = settings.downloadPath.value;
    Directory root;
    if (configured.isNotEmpty) {
      root = Directory(configured);
    } else {
      root = await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
    }
    final dir = Directory(p.join(root.path, 'AnymeX-Cast', sessionId));
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    await dir.create(recursive: true);
    return dir;
  }

  Future<void> _writeStrmFiles(Directory dir, String baseUrl) async {
    for (var i = 0; i < _episodes.length; i++) {
      final episode = _episodes[i];
      final number = episode.number.replaceAll(RegExp(r'[^0-9]'), '').padLeft(3, '0');
      final title = (episode.title ?? 'Episode $number')
          .replaceAll(RegExp(r'[\\/:*?"<>|]'), '')
          .trim();
      final fileName = '${_sessionId}_E$number${title.isEmpty ? '' : '_$title'}.strm';
      final file = File(p.join(dir.path, fileName));
      await file.writeAsString('$baseUrl/anymex/$i/stream\n');
    }
  }

  Future<List<String>> _findItemIds(Directory dir) async {
    for (var attempt = 0; attempt < 15; attempt++) {
      try {
        final response = await _request(
          'GET',
          'Items',
          query: {
            'SearchTerm': _sessionId,
            'Recursive': 'true',
            'IncludeItemTypes': 'Video',
            'Fields': 'Path',
            'Limit': '1000',
            if (userId.isNotEmpty) 'UserId': userId,
          },
        );
        final items = response['Items'] as List<dynamic>? ?? <dynamic>[];
        final ids = <String>[];
        for (final raw in items) {
          if (raw is! Map<String, dynamic>) continue;
          final path = (raw['Path'] as String?) ?? '';
          if (path.isEmpty) continue;
          final normalized = p.normalize(path).replaceAll('\\', '/').toLowerCase();
          final belongs = _episodes.indexWhere((episode) {
            final number =
                episode.number.replaceAll(RegExp(r'[^0-9]'), '').padLeft(3, '0');
            return normalized.contains('${_sessionId}_e$number'.toLowerCase());
          });
          if (belongs != -1) {
            final id = raw['Id']?.toString();
            if (id != null) ids.add(id);
          }
        }
        if (ids.isNotEmpty) return ids;
      } catch (error) {
        Logger.e('[PlaylistCast] item search failed: $error');
      }
      await Future.delayed(const Duration(seconds: 1));
    }
    return <String>[];
  }

  Future<String?> _createPlaylist() async {
    final name = playlistName.isEmpty
        ? (_media?.title ?? 'AnymeX')
        : playlistName;
    final response = await _request(
      'POST',
      'Playlists',
      query: {
        'Name': name,
        'MediaType': 'Video',
        if (userId.isNotEmpty) 'UserId': userId,
      },
      body: {
        'Name': name,
        'MediaType': 'Video',
      },
    );
    return response['Id']?.toString() ?? response['id']?.toString();
  }

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
  }) async {
    final base = serverUrl.replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$base/$path').replace(queryParameters: query);
    final request = http.Request(method, uri);
    request.headers.addAll({
      'X-Emby-Token': apiKey,
      'Accept': 'application/json',
      'Content-Type': 'application/json',
    });
    if (body != null) request.body = jsonEncode(body);

    final response = await _apiClient.send(request).timeout(
          const Duration(seconds: 30),
        );
    final text = await response.stream.bytesToString();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(
        '$method $path failed (${response.statusCode}): '
        '${text.length > 200 ? text.substring(0, 200) : text}',
      );
    }
    if (text.isEmpty) return <String, dynamic>{};
    try {
      return jsonDecode(text);
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  Future<void> _updateNotification() async {
    if (!Platform.isAndroid) return;
    if (!await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.startService(
        notificationTitle: 'AnymeX · Playlist DLNA',
        notificationText: 'Servidor ativo para Jellyfin/Emby',
        callback: startBackgroundService,
      );
    }
    await FlutterForegroundTask.updateService(
      notificationTitle: 'AnymeX · Playlist DLNA',
      notificationText:
          '${_episodes.length} episódios disponíveis · toque para abrir',
    );
  }

  int _compareEpisodes(Episode a, Episode b) {
    final first = double.tryParse(a.number.trim());
    final second = double.tryParse(b.number.trim());
    if (first != null && second != null) return first.compareTo(second);
    return a.number.compareTo(b.number);
  }
}
