import 'package:anymex/database/isar_models/episode.dart';
import 'package:anymex/utils/function.dart';

/// Immutable identity of the episode that started a next/fallback cycle.
/// It must never be rebuilt from currentEpisode after an attempt starts.
class EpisodeOriginSnapshot {
  final String normalizedNumber;
  final Map<String, String> normalizedSortMap;
  final String? normalizedLink;
  final int index;

  const EpisodeOriginSnapshot({
    required this.normalizedNumber,
    required this.normalizedSortMap,
    required this.normalizedLink,
    required this.index,
  });
}

class EpisodePlaybackMatcher {
  static EpisodeOriginSnapshot snapshot(Episode episode, {int index = -1}) {
    return EpisodeOriginSnapshot(
      normalizedNumber: normalizeNumber(episode),
      normalizedSortMap: normalizeSortMap(episode.sortMap),
      normalizedLink: normalizeLink(episode.link),
      index: index,
    );
  }

  static String normalizeNumber(Episode episode) {
    final parsed = parseEpisodeInfo(episode.number, episode.title).number;
    final raw = parsed.trim().isNotEmpty ? parsed.trim() : episode.number.trim();
    if (raw.isEmpty) return '';
    final numeric = double.tryParse(raw);
    if (numeric != null && numeric == numeric.roundToDouble()) {
      return numeric.toInt().toString();
    }
    return raw.toLowerCase();
  }

  static String? normalizeLink(String? raw) {
    final value = raw?.trim() ?? '';
    if (value.isEmpty || value == '#' || value == '/') return null;
    return value;
  }

  static Map<String, String> normalizeSortMap(Map<String, String> map) {
    final normalized = <String, String>{};
    for (final entry in map.entries) {
      final key = entry.key.trim().toLowerCase();
      final value = entry.value.trim().toLowerCase();
      if (key.isEmpty || value.isEmpty || value == key) continue;
      normalized[key] = value;
    }
    return normalized;
  }

  static bool isSeasonKey(String key) =>
      key.trim().toLowerCase().contains('season');

  static String? extractSeason(Map<String, String> map) {
    for (final entry in map.entries) {
      if (!isSeasonKey(entry.key)) continue;
      final match = RegExp(r'\d+').firstMatch(entry.value) ??
          RegExp(r'\d+').firstMatch(entry.key);
      final value = match?.group(0);
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }

  /// Returns the index of [origin] in [candidates], or null when the
  /// identity is ambiguous/absent. Link is only decisive when it is unique.
  static int? findIndex(
    List<Episode> candidates,
    EpisodeOriginSnapshot origin,
  ) {
    if (candidates.isEmpty) return null;

    final uniqueLinkIndex = _uniqueLinkIndex(candidates, origin.normalizedLink);

    final numberMatches = <int>[];
    if (origin.normalizedNumber.isNotEmpty) {
      for (var i = 0; i < candidates.length; i++) {
        if (normalizeNumber(candidates[i]) == origin.normalizedNumber) {
          numberMatches.add(i);
        }
      }
    }

    final List<int> initialPool;
    if (numberMatches.isNotEmpty) {
      initialPool = numberMatches;
    } else if (uniqueLinkIndex != null) {
      initialPool = [uniqueLinkIndex];
    } else {
      return null;
    }

    final compatible = initialPool.where((index) {
      final candidateMap =
          normalizeSortMap(candidates[index].sortMap);
      return !_hasLaneConflict(origin.normalizedSortMap, candidateMap);
    }).toList();

    if (compatible.isEmpty) {
      if (numberMatches.isNotEmpty &&
          uniqueLinkIndex != null &&
          _isCompatibleWithOrigin(
              origin.normalizedSortMap,
              normalizeSortMap(candidates[uniqueLinkIndex].sortMap))) {
        return uniqueLinkIndex;
      }
      return null;
    }

    int bestIndex = compatible.first;
    var bestScore = -1 << 30;

    for (final index in compatible) {
      final candidate = candidates[index];
      final candidateMap = normalizeSortMap(candidate.sortMap);
      var score = 0;

      if (uniqueLinkIndex == index) {
        score += 1000;
      }

      final originSeason = extractSeason(origin.normalizedSortMap);
      final candidateSeason = extractSeason(candidateMap);
      if (originSeason != null && candidateSeason != null) {
        if (originSeason == candidateSeason) score += 100;
      }

      for (final entry in origin.normalizedSortMap.entries) {
        if (isSeasonKey(entry.key)) continue;
        final other = candidateMap[entry.key];
        if (other == null) continue;
        if (other == entry.value) {
          score += 20;
        }
      }

      if (origin.normalizedLink != null &&
          normalizeLink(candidate.link) == origin.normalizedLink) {
        score += 2;
      }

      // Prefer the candidate closest to the origin position when the
      // refreshed list contains truly indistinguishable duplicates.
      if (origin.index >= 0) {
        final distance = (index - origin.index).abs();
        score -= distance.clamp(0, 1000).toInt();
      }

      if (score > bestScore) {
        bestScore = score;
        bestIndex = index;
      }
    }

    return bestIndex;
  }

  /// Returns the next episode after [originIndex] without crossing into a
  /// conflicting season/language/sort section.
  static Episode? nextInLane(
    List<Episode> list,
    int originIndex,
    EpisodeOriginSnapshot origin, {
    bool skipFiller = false,
  }) {
    if (originIndex < 0) return null;
    for (var i = originIndex + 1; i < list.length; i++) {
      final candidate = list[i];
      final candidateMap = normalizeSortMap(candidate.sortMap);
      if (_hasLaneConflict(origin.normalizedSortMap, candidateMap)) continue;
      if (origin.normalizedNumber.isNotEmpty &&
          normalizeNumber(candidate) == origin.normalizedNumber) {
        continue;
      }
      if (skipFiller && candidate.filler == true) continue;
      return candidate;
    }
    return null;
  }

  static int? _uniqueLinkIndex(
    List<Episode> candidates,
    String? normalizedLink,
  ) {
    if (normalizedLink == null) return null;
    int? found;
    for (var i = 0; i < candidates.length; i++) {
      if (normalizeLink(candidates[i].link) != normalizedLink) continue;
      if (found != null) return null;
      found = i;
    }
    return found;
  }

  static bool _isCompatibleWithOrigin(
    Map<String, String> origin,
    Map<String, String> candidate,
  ) {
    return !_hasLaneConflict(origin, candidate);
  }

  static bool _hasLaneConflict(
    Map<String, String> origin,
    Map<String, String> candidate,
  ) {
    final originSeason = extractSeason(origin);
    final candidateSeason = extractSeason(candidate);
    if (originSeason != null &&
        candidateSeason != null &&
        originSeason != candidateSeason) {
      return true;
    }

    for (final entry in origin.entries) {
      if (isSeasonKey(entry.key)) continue;
      final other = candidate[entry.key];
      if (other == null || other.isEmpty) continue;
      if (other != entry.value) return true;
    }
    return false;
  }
}
