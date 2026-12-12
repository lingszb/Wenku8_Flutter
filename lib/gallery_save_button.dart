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
