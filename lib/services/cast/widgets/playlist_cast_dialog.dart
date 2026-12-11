import 'package:anymex/database/isar_models/episode.dart';
import 'package:anymex/l10n/l10n_extension.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/services/cast/playlist_cast_controller.dart';
import 'package:anymex/utils/subtitle_translator.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_dialog.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_tile.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

/// Configuração da playlist Jellyfin/Emby antes de publicar.
class PlaylistCastDialog extends StatefulWidget {
  const PlaylistCastDialog({
    super.key,
    required this.episodes,
    required this.media,
    this.refreshEpisodes,
  });

  final List<Episode> episodes;
  final Media media;
  final Future<List<Episode>> Function()? refreshEpisodes;

  static Future<void> show(
    BuildContext context, {
    required List<Episode> episodes,
    required Media media,
    Future<List<Episode>> Function()? refreshEpisodes,
  }) {
    return showDialog<void>(
      context: context,
      builder: (context) => PlaylistCastDialog(
        episodes: episodes,
        media: media,
        refreshEpisodes: refreshEpisodes,
      ),
    );
  }

  @override
  State<PlaylistCastDialog> createState() => _PlaylistCastDialogState();
}

class _PlaylistCastDialogState extends State<PlaylistCastDialog> {
  final controller = PlaylistCastController.instance;
  late final TextEditingController _url;
  late final TextEditingController _apiKey;
  late final TextEditingController _userId;
  late final TextEditingController _playlistName;
  late final TextEditingController _audioFilter;
  late final TextEditingController _subtitleFilter;
  late bool _translate;
  late String _language;

  @override
  void initState() {
    super.initState();
    _url = TextEditingController(text: controller.serverUrl);
    _apiKey = TextEditingController(text: controller.apiKey);
    _userId = TextEditingController(text: controller.userId);
    _playlistName = TextEditingController(text: controller.playlistName);
    _audioFilter = TextEditingController(text: controller.audioFilter);
    _subtitleFilter = TextEditingController(text: controller.subtitleFilter);
    _translate = controller.translateSubtitles;
    _language = controller.translateLanguage;
  }

  @override
  void dispose() {
    _url.dispose();
    _apiKey.dispose();
    _userId.dispose();
    _playlistName.dispose();
    _audioFilter.dispose();
    _subtitleFilter.dispose();
    super.dispose();
  }

  Future<void> _publish() async {
    controller
      ..serverUrl = _url.text
      ..apiKey = _apiKey.text
      ..userId = _userId.text
      ..playlistName = _playlistName.text.isEmpty
          ? (widget.media.title ?? 'AnymeX')
          : _playlistName.text
      ..audioFilter = _audioFilter.text
      ..subtitleFilter = _subtitleFilter.text
      ..translateSubtitles = _translate
      ..translateLanguage = _language;

    final ok = await controller.publish(
      episodes: widget.episodes,
      media: widget.media,
      refreshEpisodes: widget.refreshEpisodes,
    );
    if (!mounted) return;
    if (ok) {
      successSnackBar(context.l10n.playlistCastStarted);
      Navigator.pop(context);
    } else {
      errorSnackBar(controller.lastError.value ?? context.l10n.errorOccurred);
    }
  }

  Widget _field({
    required String label,
    required TextEditingController value,
    bool obscure = false,
  }) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: value,
        obscureText: obscure,
        style: TextStyle(color: colors.onSurface, fontSize: 13),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: colors.outline.withValues(alpha: 0.4)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: colors.primary),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Obx(() => AnymeXDialog(
          title: context.l10n.playlistCastTitle,
          confirmText: context.l10n.playlistCastStart,
          isConfirmEnabled: !controller.isWorking.value,
          onConfirm: _publish,
          contentWidget: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnymeXText(
                    context.l10n.playlistCastHint,
                    size: 12,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(height: 14),
                  _field(
                    label: context.l10n.playlistCastServerUrl,
                    value: _url,
                  ),
                  _field(
                    label: context.l10n.playlistCastApiKey,
                    value: _apiKey,
                    obscure: true,
                  ),
                  _field(
                    label: context.l10n.playlistCastUserId,
                    value: _userId,
                  ),
                  _field(
                    label: context.l10n.playlistCastName,
                    value: _playlistName,
                  ),
                  const SizedBox(height: 6),
                  AnymeXText(
                    context.l10n.playlistCastFiltersHint,
                    size: 12,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(height: 8),
                  _field(
                    label: context.l10n.playlistCastAudioFilter,
                    value: _audioFilter,
                  ),
                  _field(
                    label: context.l10n.playlistCastSubtitleFilter,
                    value: _subtitleFilter,
                  ),
                  AnymeXTile.toggle(
                    icon: Icons.translate_rounded,
                    title: context.l10n.playlistCastTranslate,
                    subtitle: context.l10n.playlistCastTranslateHint,
                    value: _translate,
                    onChanged: (value) => setState(() => _translate = value),
                  ),
                  if (_translate)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: DropdownButtonFormField<String>(
                        value: _language,
                        decoration: InputDecoration(
                          labelText: context.l10n.translateTo,
                          labelStyle: TextStyle(
                            color: colors.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                        items: SubtitleTranslator.languages.entries
                            .where((entry) => entry.key != 'none')
                            .map(
                              (entry) => DropdownMenuItem<String>(
                                value: entry.key,
                                child: AnymeXText(entry.value, size: 12),
                              ),
                            )
                            .toList(),
                        onChanged: (value) =>
                            setState(() => _language = value ?? 'pt'),
                      ),
                    ),
                  if (controller.isWorking.value)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: AnymeXText(
                        controller.status.value,
                        size: 12,
                        color: colors.primary,
                      ),
                    ),
                  if (controller.lastError.value != null)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: AnymeXText(
                        controller.lastError.value!,
                        size: 12,
                        color: colors.error,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ));
  }
}
