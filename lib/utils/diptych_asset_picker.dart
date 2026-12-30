import 'package:material_ui/material_ui.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

import '../constants/app_theme.dart';
import '../screens/asset_viewer_screen.dart';
import '../widgets/live_photo_badge.dart';
import '../widgets/live_photo_settings_sheet.dart';
import '../widgets/photo_grid_picker.dart';
import 'motion_photo_helper.dart';

/// 安全的 AssetPickerProvider，防止当相册为空时出现空指针崩溃导致灰色死锁
class DiptychAssetPickerProvider extends DefaultAssetPickerProvider {
  DiptychAssetPickerProvider({
    super.maxAssets = 999,
    super.requestType = RequestType.image,
    super.pageSize = 80,
  });

  @override
  Future<void> getPaths({
    bool onlyAll = false,
    bool keepPreviousCount = false,
  }) async {
    try {
      await super.getPaths(
        onlyAll: onlyAll,
        keepPreviousCount: keepPreviousCount,
      );
      if (paths.isEmpty) {
        hasAssetsToDisplay = false;
        isAssetsEmpty = true;
        notifyListeners();
      }
    } catch (_) {
      hasAssetsToDisplay = false;
      isAssetsEmpty = true;
      notifyListeners();
    }
  }

  @override
  Future<void> getAssetsFromPath([int? page, AssetPathEntity? path]) async {
    if (currentPath == null && path == null) {
      hasAssetsToDisplay = false;
      isAssetsEmpty = true;
      notifyListeners();
      return;
    }
    await super.getAssetsFromPath(page, path);
  }
}

/// 扩展自 DefaultAssetPickerBuilderDelegate，在底部操作栏嵌入微信同款【实况】开关
class DiptychAssetPickerBuilderDelegate
    extends DefaultAssetPickerBuilderDelegate<DiptychAssetPickerProvider> {
  DiptychAssetPickerBuilderDelegate({
    required super.provider,
    required super.initialPermission,
    super.gridCount = 4,
    super.pickerTheme,
    super.gridThumbnailSize = defaultAssetGridPreviewSize,
    super.previewThumbnailSize,
    super.specialPickerType,
    super.specialItems,
    super.loadingIndicatorBuilder,
    super.selectPredicate,
    super.shouldRevertGrid,
    super.limitedPermissionOverlayPredicate,
    super.pathNameBuilder,
    super.assetsChangeCallback,
    super.assetsChangeRefreshPredicate,
    super.textDelegate,
    super.themeColor,
    super.locale,
    super.shouldAutoplayPreview = false,
    super.dragToSelect,
    super.enableLivePhoto = true,
  });

  /// 用户选中的实况 Asset ID 集合（支持每张图片独立开关实况）
  final Set<String> liveAssetIds = <String>{};

  /// 通知实况状态更新，驱动底栏和角标刷新
  final ValueNotifier<int> liveNotifier = ValueNotifier<int>(0);

  @override
  void dispose() {
    liveNotifier.dispose();
    super.dispose();
  }

  @override
  Future<void> selectAsset(
    BuildContext context,
    AssetEntity asset,
    int index,
    bool selected,
  ) async {
    await super.selectAsset(context, asset, index, selected);
    if (selected) {
      // 取消选中时同步移除实况选择；新照片默认为静态。
      liveAssetIds.remove(asset.id);
    }
    liveNotifier.value++;
  }

  @override
  Widget selectIndicator(BuildContext context, int index, AssetEntity asset) {
    final selector = super.selectIndicator(context, index, asset);
    return Stack(
      fit: StackFit.expand,
      children: [selector, _buildGridItemLiveBadge(context, asset)],
    );
  }

  /// 在相册网格缩略图左下角显示的实况角标：只要是实况照片，在缩略图清晰标示「实况」

  @override
  Future<void> viewAsset(
    BuildContext context,
    int? index,
    AssetEntity currentAsset,
  ) async {
    final revert = effectiveShouldRevertGrid(context);
    final List<AssetEntity> current;
    final int effectiveIndex;
    if (index == null) {
      current = revert
          ? provider.selectedAssets.reversed.toList(growable: false)
          : provider.selectedAssets;
      effectiveIndex = current.indexOf(currentAsset);
    } else {
      current = provider.currentAssets;
      effectiveIndex = revert ? current.length - index - 1 : index;
    }

    if (current.isEmpty) return;

    final result = await Navigator.of(context).push<List<AssetEntity>>(
      MaterialPageRoute(
        builder: (_) => DiptychAssetViewerScreen(
          previewAssets: List.unmodifiable(current),
          initialIndex: effectiveIndex >= 0 ? effectiveIndex : 0,
          provider: provider,
          liveAssetIds: liveAssetIds,
          liveNotifier: liveNotifier,
        ),
      ),
    );

    if (result != null && context.mounted) {
      Navigator.maybeOf(context)?.maybePop(result);
    }
  }

  Widget _buildGridItemLiveBadge(BuildContext context, AssetEntity asset) {
    return _AssetPickerLiveBadge(
      asset: asset,
      liveAssetIds: liveAssetIds,
      liveNotifier: liveNotifier,
    );
  }

  @override
  Widget emptyIndicator(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.photo_library_outlined,
              size: 64,
              color: Colors.white.withValues(alpha: 0.35),
            ),
            const SizedBox(height: 16),
            const Text(
              '相册中未读取到照片',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Colors.white70,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '若手机中有照片，请检查：\n1. 系统设置中是否已授予【照片和视频】全部权限\n2. 若刚修改权限或代码，请重新安装运行应用（热重载无法更新系统清单权限）',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: Colors.white.withValues(alpha: 0.4),
              ),
            ),
            const SizedBox(height: 12),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryColor,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              onPressed: PhotoManager.openSetting,
              child: const Text('去系统设置'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget confirmButton(BuildContext context) {
    return ListenableBuilder(
      listenable: provider,
      builder: (context, _) {
        final bool isSelectedNotEmpty = provider.isSelectedNotEmpty;
        final bool shouldAllowConfirm =
            isSelectedNotEmpty || provider.previousSelectedAssets.isNotEmpty;
        return MaterialButton(
          minWidth: shouldAllowConfirm ? 48 : 20,
          height: appBarItemHeight,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          color: theme.colorScheme.secondary,
          disabledColor: theme.splashColor,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(3)),
          onPressed: shouldAllowConfirm
              ? () {
                  Navigator.maybeOf(context)?.maybePop(provider.selectedAssets);
                }
              : null,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          child: Text(
            isSelectedNotEmpty
                ? '${textDelegate.confirm} (${provider.selectedAssets.length})'
                : textDelegate.confirm,
            style: TextStyle(
              color: shouldAllowConfirm
                  ? theme.textTheme.bodyLarge?.color
                  : theme.textTheme.bodySmall?.color,
              fontSize: 17,
              fontWeight: FontWeight.normal,
            ),
          ),
        );
      },
    );
  }

  @override
  Widget bottomActionBar(BuildContext context) {
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final appBarColor = theme.bottomAppBarTheme.color ?? theme.canvasColor;
    final children = <Widget>[
      if (isPermissionLimited) accessLimitedBottomTip(context),
      if (hasBottomActions)
        Container(
          height: bottomActionBarHeight + bottomPadding,
          padding: const EdgeInsets.symmetric(horizontal: 12)
              .copyWith(bottom: bottomPadding),
          color: appBarColor.withValues(
            alpha: appBarColor.a * (isAppleOS(context) ? .9 : 1),
          ),
          child: Row(
            children: <Widget>[
              if (isPreviewEnabled) previewButton(context),
              const Spacer(),
              // 微信同款「实况」配置与开关按钮（仅当选中的图片中包含实况照片时展示，没有实况的不做选择）
              ListenableBuilder(
                listenable: Listenable.merge([provider, liveNotifier]),
                builder: (context, _) {
                  final selectedAssets = provider.selectedAssets;
                  final liveAssets = selectedAssets
                      .where(
                        (a) =>
                            MotionPhotoHelper.isLiveOrCachedMotion(a) ||
                            liveAssetIds.contains(a.id),
                      )
                      .toList();

                  // 若选中的图片中没有任何实况照片，不展示实况按钮
                  if (liveAssets.isEmpty) {
                    return const SizedBox.shrink();
                  }

                  final liveCount = liveAssets
                      .where((a) => liveAssetIds.contains(a.id))
                      .length;

                  final String btnText;
                  final bool isHighlight;

                  if (liveAssets.length == 1) {
                    final isLive = liveAssetIds.contains(liveAssets.first.id);
                    btnText = '实况';
                    isHighlight = isLive;
                  } else {
                    if (liveCount == 0) {
                      btnText = '实况关 (${liveAssets.length})';
                      isHighlight = false;
                    } else if (liveCount == liveAssets.length) {
                      btnText = '实况全开 (${liveAssets.length})';
                      isHighlight = true;
                    } else {
                      btnText = '实况 ($liveCount/${liveAssets.length})';
                      isHighlight = true;
                    }
                  }

                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (liveAssets.length == 1) {
                        final asset = liveAssets.first;
                        if (liveAssetIds.contains(asset.id)) {
                          liveAssetIds.remove(asset.id);
                        } else {
                          liveAssetIds.add(asset.id);
                        }
                        liveNotifier.value++;
                      } else {
                        showMultiLiveSettingsSheet(
                          context,
                          liveAssets,
                          liveAssetIds,
                          liveNotifier,
                        );
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: isHighlight
                            ? AppTheme.primaryColor.withAlpha(230)
                            : Colors.black54,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isHighlight ? Colors.white70 : Colors.white24,
                          width: 0.8,
                        ),
                      ),
                      child: CustomPaint(
                        foregroundPainter: isHighlight
                            ? null
                            : const DiagonalSlashPainter(
                                color: Colors.white,
                                strokeWidth: 1.6,
                              ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isHighlight
                                  ? Icons.motion_photos_on
                                  : Icons.motion_photos_off_outlined,
                              size: 15,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              btnText,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: isHighlight
                                    ? FontWeight.w600
                                    : FontWeight.normal,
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
              if (isPreviewEnabled || !isSingleAssetMode)
                confirmButton(context),
            ],
          ),
        ),
    ];
    if (children.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(mainAxisSize: MainAxisSize.min, children: children);
  }
}

/// 微信风格相册选择器入口封装
class DiptychAssetPicker {
  DiptychAssetPicker._();

  static const PermissionRequestOption _permissionOption =
      PermissionRequestOption(
        androidPermission: AndroidPermission(
          type: RequestType.common,
          mediaLocation: false,
        ),
      );

  static Future<Stream<PhotoEntry>?> pickPhotos(
    BuildContext context, {
    int maxAssets = 999,
  }) async {
    final PermissionState ps = await PhotoManager.requestPermissionExtend(
      requestOption: _permissionOption,
    );
    if (!context.mounted) return null;

    if (!ps.isAuth && ps != PermissionState.limited) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('需要相册权限'),
          content: const Text('未获得相册读取权限，请在系统设置中允许访问相册后再试。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                PhotoManager.openSetting();
              },
              child: const Text('去设置'),
            ),
          ],
        ),
      );
      return null;
    }

    final provider = DiptychAssetPickerProvider(
      maxAssets: maxAssets,
      requestType: RequestType.image,
    );

    final delegate = DiptychAssetPickerBuilderDelegate(
      provider: provider,
      initialPermission: ps,
      themeColor: AppTheme.primaryColor,
      textDelegate: const AssetPickerTextDelegate(),
      enableLivePhoto: true,
      gridThumbnailSize: const ThumbnailSize.square(400),
      limitedPermissionOverlayPredicate: (state) => false,
    );

    if (!context.mounted) return null;

    List<AssetEntity>? assets;
    try {
      assets =
          await AssetPicker.pickAssetsWithDelegate<
            AssetEntity,
            AssetPathEntity,
            DiptychAssetPickerProvider,
            DiptychAssetPickerBuilderDelegate
          >(
            context,
            delegate: delegate,
            permissionRequestOption: _permissionOption,
          );
    } catch (e, stack) {
      debugPrint('AssetPicker.pickAssetsWithDelegate 异常: $e\n$stack');
      return null;
    }

    if (assets == null || assets.isEmpty) {
      return null;
    }

    return _readSelection(assets, Set.of(delegate.liveAssetIds));
  }

  static Stream<PhotoEntry> _readSelection(
    List<AssetEntity> assets,
    Set<String> liveIds,
  ) async* {
    for (final asset in assets) {
      final file = await asset.originFile;
      if (file == null) {
        throw StateError('无法读取照片原文件，请先将照片下载到本机后重试');
      }
      final isMotion = await MotionPhotoHelper.isMotionPhoto(file);
      final isLiveSelected = liveIds.contains(asset.id);
      yield PhotoEntry.file(
        file,
        isMotion: isMotion,
        uploadLive: isMotion && isLiveSelected,
      );
    }
  }
}

/// 相册缩略图网格中的实况角标：如果是实况图，显示实况角标（未选择带斜杠，选择无斜杠），非实况图不显示
class _AssetPickerLiveBadge extends StatefulWidget {
  final AssetEntity asset;
  final Set<String> liveAssetIds;
  final ValueNotifier<int> liveNotifier;

  const _AssetPickerLiveBadge({
    required this.asset,
    required this.liveAssetIds,
    required this.liveNotifier,
  });

  @override
  State<_AssetPickerLiveBadge> createState() => _AssetPickerLiveBadgeState();
}

class _AssetPickerLiveBadgeState extends State<_AssetPickerLiveBadge> {
  bool _isLive = false;

  @override
  void initState() {
    super.initState();
    _checkLive();
  }

  @override
  void didUpdateWidget(_AssetPickerLiveBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id) {
      _isLive = false;
      _checkLive();
    }
  }

  Future<void> _checkLive() async {
    if (widget.asset.isLivePhoto) {
      if (mounted) setState(() => _isLive = true);
      return;
    }
    final asset = widget.asset;
    final isLive = await MotionPhotoHelper.isMotionPhotoAsset(asset);
    if (mounted && widget.asset.id == asset.id && isLive) {
      setState(() => _isLive = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 不能选择实况的普通静态图片不显示任何角标
    if (!_isLive) return const SizedBox.shrink();

    return Positioned(
      left: 4,
      bottom: 4,
      child: ListenableBuilder(
        listenable: widget.liveNotifier,
        builder: (context, _) {
          final isSelected = widget.liveAssetIds.contains(widget.asset.id);
          return LivePhotoBadge(
            isLiveSelected: isSelected,
            onTap: () {
              if (isSelected) {
                widget.liveAssetIds.remove(widget.asset.id);
              } else {
                widget.liveAssetIds.add(widget.asset.id);
              }
              widget.liveNotifier.value++;
            },
          );
        },
      ),
    );
  }
}
