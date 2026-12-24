import 'package:anymex/database/isar_models/episode.dart';

enum EpisodeRefreshStatus {
  success,
  noSource,
  noMatch,
  empty,
  failed,
  cancelled,
}

bool isValidSourceMediaId(String? id) {
  final value = id?.trim() ?? '';
  return value.isNotEmpty && value != '0' && value != '?' && value != '??';
}

class EpisodeSourceContext {
  final String sourceId;
  final String? sourceName;
  final String sourceMediaId;
  final String mappedTitle;
  final String titleId;
  final int mediaTypeIndex;
  final int serviceIndex;

  const EpisodeSourceContext({
    required this.sourceId,
    this.sourceName,
    required this.sourceMediaId,
    required this.mappedTitle,
    required this.titleId,
    required this.mediaTypeIndex,
    required this.serviceIndex,
  });

  bool get isValid =>
      sourceId.trim().isNotEmpty && isValidSourceMediaId(sourceMediaId);

  String get persistentKey =>
      '${sourceId.trim()}_${titleId.trim()}_${mediaTypeIndex}_$serviceIndex';

  Map<String, dynamic> toJson() => {
        'sourceId': sourceId,
        'sourceName': sourceName,
        'sourceMediaId': sourceMediaId,
        'mappedTitle': mappedTitle,
        'titleId': titleId,
        'mediaTypeIndex': mediaTypeIndex,
        'serviceIndex': serviceIndex,
      };

  factory EpisodeSourceContext.fromJson(Map<String, dynamic> json) {
    return EpisodeSourceContext(
      sourceId: (json['sourceId'] ?? '').toString(),
      sourceName: json['sourceName']?.toString(),
      sourceMediaId: (json['sourceMediaId'] ?? '').toString(),
      mappedTitle: (json['mappedTitle'] ?? '').toString(),
      titleId: (json['titleId'] ?? '').toString(),
      mediaTypeIndex: (json['mediaTypeIndex'] as num?)?.toInt() ?? 0,
      serviceIndex: (json['serviceIndex'] as num?)?.toInt() ?? 0,
    );
  }
}

class EpisodeRefreshResult {
  final EpisodeRefreshStatus status;
  final List<Episode> episodes;
  final List<Episode> rawEpisodes;
  final String sourceId;

  const EpisodeRefreshResult({
    required this.status,
    this.episodes = const [],
    this.rawEpisodes = const [],
    this.sourceId = '',
  });

  bool get isSuccess =>
      status == EpisodeRefreshStatus.success && episodes.isNotEmpty;

  EpisodeRefreshResult copyWith({
    EpisodeRefreshStatus? status,
    List<Episode>? episodes,
    List<Episode>? rawEpisodes,
    String? sourceId,
  }) {
    return EpisodeRefreshResult(
      status: status ?? this.status,
      episodes: episodes ?? this.episodes,
      rawEpisodes: rawEpisodes ?? this.rawEpisodes,
      sourceId: sourceId ?? this.sourceId,
    );
  }
}

typedef EpisodeRefreshCallback = Future<EpisodeRefreshResult> Function();
