import 'dart:convert';

import 'package:anymex/database/data_keys/keys.dart';
import 'package:anymex/models/Episode/episode_source_context.dart';
import 'package:anymex/utils/logger.dart';

class EpisodeSourceContextStore {
  static void save(EpisodeSourceContext context) {
    if (!context.isValid) return;
    try {
      DynamicKeys.episodeSourceContext.set<String>(
        context.persistentKey,
        jsonEncode(context.toJson()),
      );
    } catch (e) {
      Logger.w('Failed to persist episode source context: ${e.runtimeType}');
    }
  }

  static EpisodeSourceContext? load({
    required String sourceId,
    required String titleId,
    required int mediaTypeIndex,
    required int serviceIndex,
  }) {
    try {
      final key = '${sourceId.trim()}_${titleId.trim()}_${mediaTypeIndex}_$serviceIndex';
      final raw =
          DynamicKeys.episodeSourceContext.get<String>(key, '');
      if (raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final context = EpisodeSourceContext.fromJson(decoded);
      return context.isValid ? context : null;
    } catch (_) {
      return null;
    }
  }
}
