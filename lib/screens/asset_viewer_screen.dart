import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

import '../constants/app_theme.dart';
import '../utils/motion_photo_helper.dart';
import '../widgets/image_preview_chrome.dart';
import '../widgets/live_photo_badge.dart';
import '../widgets/preview_gallery.dart';

/// 相册选图大图预览页面（微信同款：有实况的显示实况开关，勾选播放一遍，取消不播放；无实况的不显示做选择）
class DiptychAssetViewerScreen extends StatefulWidget {
  final List<AssetEntity> previewAssets;
  final int initialIndex;
  final DefaultAssetPickerProvider provider;
  final Set<String> liveAssetIds;
  final ValueNotifier<int> liveNotifier;

  const DiptychAssetViewerScreen({
    super.key,
    required this.previewAssets,
    required this.initialIndex,
    required this.provider,
    required this.liveAssetIds,
    required this.liveNotifier,
  });

  @override
  State<DiptychAssetViewerScreen> createState() =>
      _DiptychAssetViewerScreenState();
}

class _DiptychAssetViewerScreenState extends State<DiptychAssetViewerScreen> {
  late int _currentIndex;
  late PageController _pageController;

  VideoPlayerController? _videoController;
  bool _isMotionPhoto = false;
  bool _isPlaying = false;
  // Initially show only the bottom actions. A tap reveals the toolbar,
  // then subsequent taps toggle both overlays together.
  bool? _controlsVisible;
  int _checkGeneration = 0;

  // Keep quick confirmation for untouched photos, but never implicitly
  // reselect a photo the user has explicitly unchecked.
  final _deselected = <String>{};

  void _confirm(AssetEntity asset) {
    if (widget.provider.selectedAssets.isEmpty) {
      widget.provider.selectAsset(asset);
    }
    Navigator.pop(context, widget.provider.selectedAssets);
  }

  void _toggleSelection(AssetEntity asset) {
    final provider = widget.provider;
    if (!provider.selectedAssets.contains(asset)) {
      provider.selectAsset(asset);
      if (provider.selectedAssets.contains(asset)) _deselected.remove(asset.id);
      return;
    }
    _deselected.add(asset.id);
    provider.unSelectAsset(asset);
    if (widget.liveAssetIds.remove(asset.id)) {
      widget.liveNotifier.value++;
      _videoController?.pause();
      _videoController?.seekTo(Duration.zero);
      setState(() => _isPlaying = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _pageController = PageController(initialPage: widget.initialIndex);
    _checkMotionPhotoForIndex(_currentIndex);
  }

  @override
  void dispose() {
    _videoController?.dispose();
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _checkMotionPhotoForIndex(int index) async {
    final generation = ++_checkGeneration;

    final oldController = _videoController;
    _videoController = null;
    if (mounted) {
      setState(() {
        _isMotionPhoto = false;
        _isPlaying = false;
      });
    }
    await oldController?.dispose();

    if (index < 0 || index >= widget.previewAssets.length) return;
    final asset = widget.previewAssets[index];

    bool isMotion = asset.isLivePhoto;
    if (!isMotion) {
      isMotion = await MotionPhotoHelper.isMotionPhotoAsset(asset);
    }
    if (!isMotion || !mounted || generation != _checkGeneration) return;

    setState(() => _isMotionPhoto = true);

    final file = await asset.originFile ?? await asset.file;
    if (file == null || !mounted || generation != _checkGeneration) return;

    final videoFile = await MotionPhotoHelper.getOrExtractMotionVideo(file);
    if (videoFile == null || !mounted || generation != _checkGeneration) return;

    final controller = VideoPlayerController.file(videoFile);
    try {
      await controller.initialize();
      if (!mounted || generation != _checkGeneration) {
        await controller.dispose();
        return;
      }

      controller.addListener(() {
        if (!mounted || generation != _checkGeneration) return;
        if (controller.value.isInitialized) {
          final isEnded =
              controller.value.position >= controller.value.duration;
          if (isEnded && _isPlaying) {
            setState(() => _isPlaying = false);
            controller.pause();
            controller.seekTo(Duration.zero);
          }
        }
      });

      setState(() {
        _videoController = controller;
        _isMotionPhoto = true;
      });
    } catch (_) {
      await controller.dispose();
    }
  }

  void _onPageChanged(int index) {
    if (_isPlaying && _videoController != null) {
      _videoController!.pause();
      _videoController!.seekTo(Duration.zero);
      _isPlaying = false;
    }
    setState(() => _currentIndex = index);
    _checkMotionPhotoForIndex(index);
  }

  @override
  Widget build(BuildContext context) {
    final currentAsset = widget.previewAssets[_currentIndex];

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // 1. 照片手势缩放与翻页
          PreviewGallery(
            itemCount: widget.previewAssets.length,
            imageAt: (index) =>
                AssetEntityImageProvider(widget.previewAssets[index]),
            toolbarVisible: _controlsVisible == true,
            bottomVisible: _controlsVisible != false,
            toolbarHeight: 60,
            onTap: () =>
                setState(() => _controlsVisible = _controlsVisible != true),
            loadingBuilder: (index) => Center(
              child: Image(
                image: AssetEntityImageProvider(
                  widget.previewAssets[index],
                  isOriginal: false,
                  thumbnailSize: const ThumbnailSize.square(400),
                ),
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            ),
            pageController: _pageController,
            onPageChanged: _onPageChanged,
          ),

          // 2. 视频贴合层：播放中显示
          if (_isMotionPhoto &&
              _isPlaying &&
              _videoController != null &&
              _videoController!.value.isInitialized)
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: AspectRatio(
                    aspectRatio: _videoController!.value.aspectRatio,
                    child: VideoPlayer(_videoController!),
                  ),
                ),
              ),
            ),

          // 3. 顶部操作栏
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: ImagePreviewChrome(
              visible: _controlsVisible == true,
              child: ImagePreviewGlass(
                child: Padding(
                  padding: EdgeInsets.only(
                    top: MediaQuery.paddingOf(context).top + 4,
                    left: 8,
                    right: 16,
                    bottom: 8,
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(
                          Icons.arrow_back_ios_new,
                          color: Colors.white,
                          size: 20,
                        ),
                        onPressed: () => Navigator.pop(context),
                      ),
                      const Spacer(),
                      Text(
                        '${_currentIndex + 1} / ${widget.previewAssets.length}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const Spacer(),
                      ListenableBuilder(
                        listenable: widget.provider,
                        builder: (context, _) {
                          final isSelected = widget.provider.selectedAssets
                              .contains(currentAsset);
                          return GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => _toggleSelection(currentAsset),
                            child: Semantics(
                              button: true,
                              checked: isSelected,
                              label: isSelected ? '取消选择照片' : '选择照片',
                              child: SizedBox.square(
                                dimension: 48,
                                child: Center(
                                  child: Container(
                                    width: 26,
                                    height: 26,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: isSelected
                                          ? AppTheme.primaryColor
                                          : Colors.black38,
                                      border: Border.all(
                                        color: Colors.white,
                                        width: 1.5,
                                      ),
                                    ),
                                    child: isSelected
                                        ? const Icon(
                                            Icons.check,
                                            size: 16,
                                            color: Colors.white,
                                          )
                                        : null,
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // 4. 底部微信同款「实况」开关与「完成」确定按钮
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: ImagePreviewChrome(
              visible: _controlsVisible != false,
              child: ImagePreviewGlass(
                child: Padding(
                  padding: EdgeInsets.only(
                    left: 16,
                    right: 16,
                    top: 12,
                    bottom: MediaQuery.paddingOf(context).bottom + 12,
                  ),
                  child: Row(
                    children: [
                      // 实况开关（仅当当前图片为实况时显示，非实况图绝不显示做选择）
                      if (_isMotionPhoto)
                        ListenableBuilder(
                          listenable: widget.liveNotifier,
                          builder: (context, _) {
                            final isLiveSelected = widget.liveAssetIds.contains(
                              currentAsset.id,
                            );

                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () async {
                                final newLive = !isLiveSelected;
                                if (newLive) {
                                  widget.liveAssetIds.add(currentAsset.id);
                                } else {
                                  widget.liveAssetIds.remove(currentAsset.id);
                                }
                                widget.liveNotifier.value++;

                                if (newLive) {
                                  // 勾选实况：播放一遍实况
                                  if (_videoController != null &&
                                      _videoController!.value.isInitialized) {
                                    await _videoController!.seekTo(
                                      Duration.zero,
                                    );
                                    await _videoController!.play();
                                    if (mounted) {
                                      setState(() => _isPlaying = true);
                                    }
                                  }
                                } else {
                                  // 取消实况：不播放
                                  if (_videoController != null &&
                                      _videoController!.value.isInitialized) {
                                    await _videoController!.pause();
                                    await _videoController!.seekTo(
                                      Duration.zero,
                                    );
                                  }
                                  if (mounted) {
                                    setState(() => _isPlaying = false);
                                  }
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: isLiveSelected
                                      ? AppTheme.primaryColor.withAlpha(230)
                                      : Colors.black54,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: isLiveSelected
                                        ? Colors.white70
                                        : Colors.white30,
                                    width: 0.8,
                                  ),
                                ),
                                child: CustomPaint(
                                  foregroundPainter: isLiveSelected
                                      ? null
                                      : const DiagonalSlashPainter(
                                          color: Colors.white,
                                          strokeWidth: 1.6,
                                        ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        isLiveSelected
                                            ? Icons.motion_photos_on
                                            : Icons.motion_photos_off_outlined,
                                        size: 15,
                                        color: Colors.white,
                                      ),
                                      const SizedBox(width: 4),
                                      const Text(
                                        '实况',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      const Spacer(),
                      // 完成按钮
                      ListenableBuilder(
                        listenable: widget.provider,
                        builder: (context, _) {
                          final count = widget.provider.selectedAssets.length;
                          final label = count > 0 ? '完成 ($count)' : '完成';
                          return ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppTheme.primaryColor,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(6),
                              ),
                            ),
                            onPressed:
                                count == 0 &&
                                    _deselected.contains(currentAsset.id)
                                ? null
                                : () => _confirm(currentAsset),
                            child: Text(
                              label,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
