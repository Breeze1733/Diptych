import 'package:material_ui/material_ui.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

import '../constants/app_theme.dart';
import 'live_photo_badge.dart';

/// 当选了多张图片时，弹出底部抽屉分别设置每张实况图片的实况开关（仅展示实况图，非实况图不做选择）
void showMultiLiveSettingsSheet(
  BuildContext context,
  List<AssetEntity> liveAssets,
  Set<String> liveAssetIds,
  ValueNotifier<int> liveNotifier,
) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF232323),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (sheetContext) {
      return StatefulBuilder(
        builder: (ctx, setSheetState) {
          final liveCount = liveAssets
              .where((a) => liveAssetIds.contains(a.id))
              .length;

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Row(
                    children: [
                      const Text(
                        '设置实况照片',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '($liveCount/${liveAssets.length} 张开启)',
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 13,
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          setSheetState(() {
                            for (final a in liveAssets) {
                              liveAssetIds.add(a.id);
                            }
                          });
                          liveNotifier.value++;
                        },
                        child: const Text(
                          '全开',
                          style: TextStyle(color: AppTheme.primaryColor),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          setSheetState(() {
                            for (final a in liveAssets) {
                              liveAssetIds.remove(a.id);
                            }
                          });
                          liveNotifier.value++;
                        },
                        child: const Text(
                          '全关',
                          style: TextStyle(color: Colors.white70),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * 0.45,
                    ),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: liveAssets.length,
                      separatorBuilder: (_, _) =>
                          const Divider(color: Colors.white10, height: 1),
                      itemBuilder: (context, index) {
                        final asset = liveAssets[index];
                        final isLive = liveAssetIds.contains(asset.id);

                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Image(
                                  image: AssetEntityImageProvider(
                                    asset,
                                    isOriginal: false,
                                    thumbnailSize: const ThumbnailSize.square(
                                      120,
                                    ),
                                  ),
                                  width: 48,
                                  height: 48,
                                  fit: BoxFit.cover,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '照片 ${index + 1}',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      isLive ? '作为实况照片上传' : '仅上传普通静态照片',
                                      style: TextStyle(
                                        color: isLive
                                            ? AppTheme.primaryColor
                                            : Colors.white38,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  setSheetState(() {
                                    if (isLive) {
                                      liveAssetIds.remove(asset.id);
                                    } else {
                                      liveAssetIds.add(asset.id);
                                    }
                                  });
                                  liveNotifier.value++;
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isLive
                                        ? AppTheme.primaryColor.withAlpha(230)
                                        : Colors.black54,
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: isLive
                                          ? Colors.white70
                                          : Colors.white24,
                                      width: 0.8,
                                    ),
                                  ),
                                  child: CustomPaint(
                                    foregroundPainter: isLive
                                        ? null
                                        : const DiagonalSlashPainter(
                                            color: Colors.white,
                                            strokeWidth: 1.6,
                                          ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          isLive
                                              ? Icons.motion_photos_on
                                              : Icons
                                                    .motion_photos_off_outlined,
                                          size: 14,
                                          color: Colors.white,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          '实况',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 12,
                                            fontWeight: isLive
                                                ? FontWeight.w600
                                                : FontWeight.normal,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    height: 42,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primaryColor,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: () => Navigator.pop(sheetContext),
                      child: const Text(
                        '确定',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}
