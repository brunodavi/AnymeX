import 'dart:math';

import 'package:anymex/controllers/source/episode_source_context_store.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/database/isar_models/episode.dart';
import 'package:anymex/models/Episode/episode_source_context.dart';
import 'package:anymex/utils/episode_playback_matcher.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/logger.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    as d;
import 'package:get/get.dart';

class EpisodeListPipeline {
  static List<Episode> convert(List<dynamic> episodes, String title) {
    final converted =
        episodes.map((episode) => DEpisodeToEpisode(episode)).toList();
    if (converted.isEmpty) return converted;
    return converted;
  }

  static List<Episode> renew(List<Episode> episodes) {
    for (final episode in episodes) {
      if (episode.title?.toLowerCase().contains('[filler]') ?? false) {
        episode.filler = true;
      }
      final info = parseEpisodeInfo(episode.number, episode.title);
      if (info.number.isNotEmpty && info.number != episode.number) {
        episode.number = info.number;
      }
      if (info.season != null &&
          episode.sortMap['season'] == null &&
          episode.sortMap['Season'] == null) {
        final map = Map<String, String>.from(episode.sortMap);
        map['season'] = info.season!;
        episode.headers = map;
      }
    }
    if (episodes.any((episode) => episode.sortMap.isNotEmpty)) {
      return episodes;
    }
    if (episodes.length >= 3 &&
        (int.tryParse(episodes[0].number) ?? 0) > 3 &&
        (int.tryParse(episodes[1].number) ?? 0) > 3 &&
        (int.tryParse(episodes[2].number) ?? 0) > 3) {
      for (int i = 0; i < episodes.length; i++) {
        episodes[i].number = (i + 1).toString();
      }
      return episodes;
    }
    final Set<String> seenNumbers = {};
    return episodes.map((episode) {
      if (seenNumbers.contains(episode.number)) {
        episode.number = (seenNumbers.length + 1).toString();
      }
      seenNumbers.add(episode.number);
      return episode;
    }).toList();
  }

  static List<Episode> preserveMetadata(
    List<Episode> fresh, {
    List<Episode> previous = const [],
  }) {
    if (fresh.isEmpty || previous.isEmpty) return fresh;
    for (var i = 0; i < fresh.length; i++) {
      final candidate = fresh[i];
      final snapshot = EpisodePlaybackMatcher.snapshot(candidate, index: i);
      final previousIndex =
          EpisodePlaybackMatcher.findIndex(previous, snapshot);
      if (previousIndex == null) continue;
      final old = previous[previousIndex];

      if ((candidate.title ?? '').trim().isEmpty &&
          (old.title ?? '').trim().isNotEmpty) {
        candidate.title = old.title;
      }
      if ((candidate.desc ?? '').trim().isEmpty &&
          (old.desc ?? '').trim().isNotEmpty) {
        candidate.desc = old.desc;
      }
      if ((candidate.thumbnail ?? '').trim().isEmpty &&
          (old.thumbnail ?? '').trim().isNotEmpty) {
        candidate.thumbnail = old.thumbnail;
      }
      if (candidate.filler == null && old.filler != null) {
        candidate.filler = old.filler;
      }
      if ((candidate.dateUpload ?? '').trim().isEmpty &&
          (old.dateUpload ?? '').trim().isNotEmpty) {
        candidate.dateUpload = old.dateUpload;
      }
    }
    return fresh;
  }
}

class EpisodeSourceRefresher {
  static Future<EpisodeRefreshResult> refresh(
    EpisodeSourceContext context,
  ) async {
    if (!context.isValid) {
      Logger.w(
        'Episode refresh skipped: invalid source context '
        '(sourceId=${context.sourceId}, stage=validate)',
      );
      return EpisodeRefreshResult(
        status: EpisodeRefreshStatus.noMatch,
        sourceId: context.sourceId,
      );
    }

    final sourceController = Get.find<SourceController>();
    d.Source? source;
    for (final candidate in sourceController.installedExtensions) {
      if (candidate.id?.toString() == context.sourceId) {
        source = candidate;
        break;
      }
    }
    if (source == null && context.sourceName != null) {
      for (final candidate in sourceController.installedExtensions) {
        if (candidate.name == context.sourceName) {
          source = candidate;
          break;
        }
      }
    }
    if (source == null) {
      Logger.w(
        'Episode refresh failed: source unavailable '
        '(sourceId=${context.sourceId}, stage=resolve_source)',
      );
      return EpisodeRefreshResult(
        status: EpisodeRefreshStatus.noSource,
        sourceId: context.sourceId,
      );
    }

    final token =
        'episode_refresh_${DateTime.now().microsecondsSinceEpoch}_${Random().nextInt(1 << 31)}';
    try {
      final data = await source.methods.getDetail(
        d.DMedia.withUrl(context.sourceMediaId),
        parameters: d.SourceParams(cancelToken: token),
      );
      final episodes = data.episodes;
      if (episodes == null || episodes.isEmpty) {
        Logger.w(
          'Episode refresh returned empty list '
          '(sourceId=${context.sourceId}, stage=empty_response)',
        );
        return EpisodeRefreshResult(
          status: EpisodeRefreshStatus.empty,
          sourceId: context.sourceId,
        );
      }

      final raw = EpisodeListPipeline.convert(
        episodes.reversed.toList(),
        context.mappedTitle,
      );
      if (raw.isEmpty) {
        Logger.w(
          'Episode refresh converted to empty list '
          '(sourceId=${context.sourceId}, stage=convert)',
        );
        return EpisodeRefreshResult(
          status: EpisodeRefreshStatus.empty,
          sourceId: context.sourceId,
        );
      }

      final renewed = EpisodeListPipeline.renew(
        raw.map((episode) => episode.clone()).toList(),
      );
      Logger.i(
        'Episode refresh received ${renewed.length} episode(s) '
        '(sourceId=${context.sourceId}, stage=success)',
      );
      return EpisodeRefreshResult(
        status: EpisodeRefreshStatus.success,
        episodes: renewed,
        rawEpisodes: raw,
        sourceId: context.sourceId,
      );
    } catch (e) {
      Logger.w(
        'Episode refresh failed (sourceId=${context.sourceId}, '
        'error=${e.runtimeType}, stage=get_detail)',
      );
      return EpisodeRefreshResult(
        status: EpisodeRefreshStatus.failed,
        sourceId: context.sourceId,
      );
    }
  }

  static void saveContext(EpisodeSourceContext context) {
    if (context.isValid) EpisodeSourceContextStore.save(context);
  }
}
