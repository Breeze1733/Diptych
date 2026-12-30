import 'package:material_ui/material_ui.dart';

import '../models/moment.dart';
import '../utils/date_helper.dart';
import 'private_network_image.dart';

Future<bool?> showMomentConflictDialog(
  BuildContext context,
  Moment latest,
) => showDialog<bool>(
  context: context,
  builder: (ctx) => AlertDialog(
    title: const Text('当天已有其他版本'),
    content: SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('服务器版本 · ${DateHelper.toFriendlyDateTime(latest.updatedAt)}'),
          Text('心情 ${latest.mood ?? '未填'} · ${latest.imageUrls.length} 张照片'),
          const SizedBox(height: 12),
          SelectableText(latest.feeling.isEmpty ? '（无正文）' : latest.feeling),
          if (latest.imageUrls.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final url in latest.imageUrls)
                    PrivateNetworkImage(
                      imageUrl: url,
                      usePreview: true,
                      width: 64,
                      height: 64,
                      fit: BoxFit.cover,
                    ),
                ],
              ),
            ),
          const SizedBox(height: 16),
          const Text('草稿已保留。选择继续后，请核对草稿，再次发布会替换上面的正文、心情和照片。'),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(ctx, false),
        child: const Text('暂不替换'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(ctx, true),
        child: const Text('用草稿继续编辑'),
      ),
    ],
  ),
);
