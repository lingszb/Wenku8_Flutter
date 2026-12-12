import 'app_ui.dart';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

String gallerySaveFailureMessage(Object error) =>
    error is PlatformException && error.message?.trim().isNotEmpty == true
    ? error.message!
    : '图片未保存到相册，请重试';

class GallerySaveButton extends StatefulWidget {
  const GallerySaveButton({
    super.key,
    this.enabled = true,
    required this.foreground,
    required this.background,
    required this.onSave,
    required this.onError,
    required this.builder,
  });

  static const double minimumWidth = 120;
  static const double height = 44;
  final bool enabled;
  final Color foreground, background;
  final Future<void> Function(String? authorizationToken) onSave;
  final ValueChanged<PlatformException> onError;
  final Widget Function(VoidCallback? onPressed) builder;

  @override
  State<GallerySaveButton> createState() => _GallerySaveButtonState();
}

class _GallerySaveButtonState extends State<GallerySaveButton> {
  bool _saving = false;
  bool get _enabled => widget.enabled && !_saving;

  Future<void> _save(String? token) async {
    if (!_enabled) return;
    setState(() => _saving = true);
    try {
      await widget.onSave(token);
    } catch (error) {
      if (mounted) {
        widget.onError(
          error is PlatformException
              ? error
              : PlatformException(
                  code: 'gallery_save',
                  message: gallerySaveFailureMessage(error),
                ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(_enabled ? () => _save(null) : null);
}

/// One output toolbar. Each feature owns its own rendering and retry state.
class ImageExportActions extends StatelessWidget {
  const ImageExportActions({
    super.key,
    required this.busy,
    required this.saveKey,
    required this.shareKey,
    required this.onSave,
    required this.onShare,
    required this.onError,
    this.ready = true,
    this.paged = false,
  });
  final bool busy, ready, paged;
  final Key saveKey, shareKey;
  final Future<void> Function(String?) onSave;
  final VoidCallback onShare;
  final ValueChanged<PlatformException> onError;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final stacked =
          box.maxWidth < MediaQuery.textScalerOf(context).scale(14) * 12 + 80;
      final width = stacked ? box.maxWidth : (box.maxWidth - 10) / 2;
      return Wrap(
        spacing: 10,
        runSpacing: 6,
        children: [
          SizedBox(
            width: width,
            child: GallerySaveButton(
              enabled: ready && !busy,
              foreground: const Color(0xffffffff),
              background: const Color(0xff25685a),
              onSave: onSave,
              onError: onError,
              builder: (press) => GlassTextButton(
                key: saveKey,
                onPressed: press,
                child: AppText(
                  busy
                      ? '正在生成…'
                      : paged
                      ? '保存此页图片'
                      : '保存图片',
                ),
              ),
            ),
          ),
          SizedBox(
            width: width,
            child: GlassTextButton(
              key: shareKey,
              onPressed: ready && !busy ? onShare : null,
              child: AppText(paged ? '分享此页' : '分享图片'),
            ),
          ),
        ],
      );
    },
  );
}
