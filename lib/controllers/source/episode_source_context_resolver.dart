import 'package:anymex/controllers/service_handler/service_handler.dart';
import 'package:anymex/controllers/source/episode_source_context_store.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/controllers/source/source_mapper.dart';
import 'package:anymex/database/data_keys/keys.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/models/Episode/episode_source_context.dart';
import 'package:anymex/utils/logger.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    as d;
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    show ItemType;
import 'package:get/get.dart';

class EpisodeSourceContextResolver {
  static Future<EpisodeSourceContext?> resolveForHistory(
    OfflineMedia media,
    d.Source source,
  ) async {
    final sourceId = source.id?.toString().trim() ?? '';
    final titleId = (media.mediaId ?? '').trim();
    final mediaTypeIndex = media.mediaTypeIndex ?? ItemType.anime.index;
    final serviceIndex = media.serviceIndex ?? ServicesType.anilist.index;
    if (sourceId.isEmpty || titleId.isEmpty) return null;

    final existing = EpisodeSourceContextStore.load(
      sourceId: sourceId,
      titleId: titleId,
      mediaTypeIndex: mediaTypeIndex,
      serviceIndex: serviceIndex,
    );
    if (existing != null) return existing;

    if (serviceIndex == ServicesType.extensions.index &&
        isValidSourceMediaId(titleId)) {
      final direct = EpisodeSourceContext(
        sourceId: sourceId,
        sourceName: source.name,
        sourceMediaId: titleId,
        mappedTitle: media.english?.trim().isNotEmpty == true
            ? media.english!.trim()
            : (media.name ?? '').trim(),
        titleId: titleId,
        mediaTypeIndex: mediaTypeIndex,
        serviceIndex: serviceIndex,
      );
      EpisodeSourceContextStore.save(direct);
      return direct;
    }

    final english = media.english?.trim().isNotEmpty == true
        ? media.english!.trim()
        : (media.name ?? '').trim();
    final romaji = media.jname?.trim().isNotEmpty == true
        ? media.jname!.trim()
        : (media.name ?? '').trim();
    if (english.isEmpty && romaji.isEmpty) return null;

    try {
      // SourceMapper resolves the search target from the active/sticky
      // source for this media id. Pin both to the source that produced the
      // history entry so the remapped id belongs to the same sourceId.
      Get.find<SourceController>()
          .setActiveSource(source, mediaId: titleId);
      final mappingKey = '$sourceId-$titleId-$serviceIndex';
      final mapped = await SourceMapper.mapMedia(
        ['${english.isEmpty ? romaji : english}*ANIME', romaji],
        RxString(''),
        mediaId: titleId,
        type: ItemType.anime,
        savedTitle: DynamicKeys.mappedMediaTitle.get<String?>(mappingKey, null),
      );
      if (mapped == null || !isValidSourceMediaId(mapped.id)) {
        Logger.w(
          'History remap produced no valid match '
          '(sourceId=$sourceId, stage=remap)',
        );
        return null;
      }

      final context = EpisodeSourceContext(
        sourceId: sourceId,
        sourceName: source.name,
        sourceMediaId: mapped.id,
        mappedTitle: (mapped.title ?? '').trim(),
        titleId: titleId,
        mediaTypeIndex: mediaTypeIndex,
        serviceIndex: serviceIndex,
      );
      if (!context.isValid) return null;
      EpisodeSourceContextStore.save(context);
      DynamicKeys.mappedMediaTitle.set<String>(mappingKey, context.mappedTitle);
      return context;
    } catch (e) {
      Logger.w(
        'History remap failed (sourceId=$sourceId, '
        'error=${e.runtimeType}, stage=remap)',
      );
      return null;
    }
  }
}
