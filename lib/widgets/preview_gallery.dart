import 'package:material_ui/material_ui.dart';
import 'package:photo_view/photo_view.dart';

/// Common gesture handling for the diary, editor and device album.
class PreviewGallery extends StatelessWidget {
  const PreviewGallery({
    super.key,
    required this.itemCount,
    required this.imageAt,
    required this.pageController,
    required this.onPageChanged,
    required this.onTap,
    required this.loadingBuilder,
    required this.toolbarVisible,
    required this.bottomVisible,
    required this.toolbarHeight,
  });

  final int itemCount;
  final ImageProvider Function(int) imageAt;
  final PageController pageController;
  final ValueChanged<int> onPageChanged;
  final VoidCallback onTap;
  final Widget Function(int) loadingBuilder;
  final bool toolbarVisible;
  final bool bottomVisible;
  final double toolbarHeight;

  @override
  Widget build(BuildContext context) => PhotoViewGestureDetectorScope(
    axis: Axis.horizontal,
    child: PageView.builder(
      controller: pageController,
      itemCount: itemCount,
      onPageChanged: onPageChanged,
      itemBuilder: (context, index) => ClipRect(
        child: _PreviewPhoto(
          image: imageAt(index),
          onTap: onTap,
          loadingBuilder: () => loadingBuilder(index),
          toolbarHeight: toolbarVisible ? toolbarHeight : 0,
          bottomVisible: bottomVisible,
        ),
      ),
    ),
  );
}

class _PreviewPhoto extends StatefulWidget {
  const _PreviewPhoto({
    required this.image,
    required this.onTap,
    required this.loadingBuilder,
    required this.toolbarHeight,
    required this.bottomVisible,
  });

  final ImageProvider image;
  final VoidCallback onTap;
  final Widget Function() loadingBuilder;
  final bool bottomVisible;
  final double toolbarHeight;

  @override
  State<_PreviewPhoto> createState() => _PreviewPhotoState();
}

class _PreviewPhotoState extends State<_PreviewPhoto> {
  ImageStream? _stream;
  ImageInfo? _frame;
  bool _failed = false;
  late final _listener = ImageStreamListener(
    (frame, _) => setState(() => _replaceFrame(frame)),
    onError: (_, _) => setState(() => _failed = true),
  );

  // Measure and show the very same decoded frame, including EXIF rotation.
  // Keep the preview on screen while the original is loading.
  void _replaceFrame(ImageInfo frame) {
    final old = _frame;
    _frame = frame;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(_PreviewPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image) _resolve();
  }

  void _resolve() {
    final stream = widget.image.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = stream;
    _failed = false;
    stream.addListener(_listener);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _frame?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _frame?.image;
    if (image == null) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: !_failed
            ? widget.loadingBuilder()
            : const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.broken_image, size: 48, color: Colors.white54),
                    SizedBox(height: 8),
                    Text('图片加载失败', style: TextStyle(color: Colors.white54)),
                  ],
                ),
              ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.biggest;
        final size = Size(image.width.toDouble(), image.height.toDouble());
        final ratio = size.height / size.width;
        final photo = RawImage(image: image, fit: BoxFit.fill);
        if (ratio < 2 || ratio * viewport.width <= viewport.height) {
          return PhotoView.customChild(
            key: ValueKey(viewport),
            customSize: viewport,
            childSize: size,
            initialScale: PhotoViewComputedScale.contained,
            minScale: PhotoViewComputedScale.contained,
            maxScale: PhotoViewComputedScale.covered * 4,
            onTapUp: (_, _, _) => widget.onTap(),
            child: photo,
          );
        }

        final safe = MediaQuery.paddingOf(context);
        final inset = EdgeInsets.only(
          top: safe.top + widget.toolbarHeight,
          bottom: safe.bottom + (widget.bottomVisible ? 72 : 0),
        );
        return Padding(
          padding: inset,
          child: _LongPhoto(
            key: ValueKey(viewport),
            viewport: inset.deflateSize(viewport),
            ratio: ratio,
            onTap: widget.onTap,
            photo: photo,
          ),
        );
      },
    );
  }
}

/// Use screen-width units so a higher-resolution original opens at the
/// same point in the screenshot as its preview.
class _LongPhoto extends StatefulWidget {
  const _LongPhoto({
    super.key,
    required this.viewport,
    required this.ratio,
    required this.onTap,
    required this.photo,
  });

  final Size viewport;
  final double ratio;
  final VoidCallback onTap;
  final Widget photo;

  @override
  State<_LongPhoto> createState() => _LongPhotoState();
}

class _LongPhotoState extends State<_LongPhoto>
    with SingleTickerProviderStateMixin {
  final _view = PhotoViewController();
  late final _zoom = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  );
  Offset _tap = Offset.zero;

  void _toggleZoom() {
    final start = _view.scale ?? 1;
    final end = start > 1.01 ? 1.0 : 2.0;
    final anchor = _tap - Offset(widget.viewport.width / 2, 0);
    final point = (anchor - _view.position) / start;
    void update() {
      final scale =
          start + (end - start) * Curves.easeOut.transform(_zoom.value);
      _view.updateMultiple(scale: scale, position: anchor - point * scale);
    }

    _zoom.stop();
    _zoom.addListener(update);
    _zoom
        .forward(from: 0)
        .whenCompleteOrCancel(() => _zoom.removeListener(update));
  }

  @override
  void dispose() {
    _zoom.dispose();
    _view.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = widget.viewport.width;
    return Listener(
      onPointerDown: (_) => _zoom.stop(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRect(
            child: PhotoView.customChild(
              controller: _view,
              customSize: widget.viewport,
              childSize: Size(width, width * widget.ratio),
              basePosition: Alignment.topCenter,
              initialScale: 1.0,
              minScale: 1.0,
              maxScale: 4.0,
              onTapUp: (_, _, _) => widget.onTap(),
              child: widget.photo,
            ),
          ),
          // Handle double taps in viewport coordinates, even far down the image.
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onDoubleTapDown: (details) => _tap = details.localPosition,
            onDoubleTap: _toggleZoom,
          ),
        ],
      ),
    );
  }
}
