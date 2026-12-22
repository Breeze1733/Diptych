import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:diptych/services/private_image_cache.dart';
import 'package:diptych/widgets/image_gallery.dart';
import 'package:diptych/widgets/photo_grid_picker.dart';
import 'package:diptych/utils/diptych_asset_picker.dart';
import 'package:diptych/widgets/preview_gallery.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

AssetEntity photo(String id, int height) =>
    AssetEntity(id: id, typeInt: 1, width: 200, height: height);

Future<void> cachePhoto(AssetEntity asset) async {
  final frame = await createTestImage(width: asset.width, height: asset.height);
  imageCache.putIfAbsent(
    AssetEntityImageProvider(asset),
    () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: frame))),
  );
}

class _Cache extends Fake implements PrivateImageCache {
  @override
  Stream<String> get changes => const Stream.empty();
  @override
  String displayKey(String url) => url;
  @override
  bool supportsPreviews(String url) => false;
  @override
  Future<Null> getOriginalFromCache(String url) async => null;
  @override
  Future<Null> getInfo(String url, {bool withPreview = false}) async => null;
}

void main() {
  for (final local in [true, false]) {
    testWidgets('diary preview fits width and toggles toolbar (local=$local)', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final cache = _Cache();
      const url = 'https://example.invalid/long.png';
      final file = File('test-screenshot.png');
      final ImageProvider provider = local
          ? FileImage(file)
          : CachedNetworkImageProvider(url, cacheManager: cache, cacheKey: url);
      final frame = await tester.runAsync(
        () => createTestImage(width: 120, height: 900),
      );
      imageCache.putIfAbsent(
        provider,
        () => OneFrameImageStreamCompleter(
          Future.value(ImageInfo(image: frame!)),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: FullScreenImage(
            entries: local ? [PhotoEntry.file(file)] : null,
            urls: local ? null : [url],
            cacheManager: cache,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final photo = find.byType(RawImage);
      expect(tester.getTopLeft(photo), Offset.zero);
      expect(tester.getTopRight(photo), const Offset(390, 0));
      expect(find.byType(BackButton).hitTestable(), findsNothing);
      for (final visible in [true, false]) {
        await tester.tapAt(const Offset(180, 350));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(
          find.byType(BackButton).hitTestable(),
          visible ? findsOneWidget : findsNothing,
        );
      }
    });
  }
  for (final screen in const [Size(320, 640), Size(393, 852), Size(430, 932)]) {
    testWidgets('screenshot immediately fills width on $screen', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(screen);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final asset = photo('screen-$screen', 2400);
      await tester.runAsync(() => cachePhoto(asset));
      final controller = PageController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PreviewGallery(
            itemCount: 1,
            imageAt: (_) => AssetEntityImageProvider(asset),
            pageController: controller,
            onPageChanged: (_) {},
            onTap: () {},
            loadingBuilder: (_) => const SizedBox(),
            toolbarVisible: false,
            bottomVisible: true,
            toolbarHeight: 56,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final box = tester.renderObject<RenderBox>(find.byType(RawImage));
      expect(box.localToGlobal(Offset.zero), Offset.zero);
      expect(
        box.localToGlobal(box.size.topRight(Offset.zero)),
        Offset(screen.width, 0),
      );
      expect(box.size.height, screen.width * 12);
    });
  }

  testWidgets(
    'long screenshot starts at top, pans vertically and pages horizontally',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final photos = [photo('long', 1000), photo('normal', 300)];
      for (final asset in photos) {
        await tester.runAsync(() => cachePhoto(asset));
      }
      final controller = PageController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PreviewGallery(
            itemCount: photos.length,
            imageAt: (i) => AssetEntityImageProvider(photos[i]),
            pageController: controller,
            onPageChanged: (_) {},
            onTap: () {},
            loadingBuilder: (_) => const SizedBox(),
            toolbarVisible: true,
            bottomVisible: true,
            toolbarHeight: 56,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Rect bounds() {
        final box = tester.renderObject<RenderBox>(find.byType(RawImage));
        return Rect.fromPoints(
          box.localToGlobal(Offset.zero),
          box.localToGlobal(box.size.bottomRight(Offset.zero)),
        );
      }

      expect(bounds(), const Rect.fromLTWH(0, 56, 360, 1800));
      await tester.timedDrag(
        find.byType(PageView),
        const Offset(0, -300),
        const Duration(milliseconds: 450),
      );
      await tester.pumpAndSettle();
      expect(bounds().top, lessThan(0));
      final before = bounds();
      Future<void> doubleTap() async {
        await tester.tapAt(const Offset(180, 300));
        await tester.pump(const Duration(milliseconds: 70));
        await tester.tapAt(const Offset(180, 300));
        await tester.pumpAndSettle();
      }

      await doubleTap();
      expect(bounds().width, 720);
      expect(300 - bounds().top, closeTo(2 * (300 - before.top), 1));
      await doubleTap();
      expect(bounds().width, 360);
      expect(bounds().top, closeTo(before.top, 1));
      expect(controller.page, 0);
      await tester.drag(find.byType(PageView), const Offset(-320, 0));
      await tester.pumpAndSettle();
      expect(controller.page, 1);
      expect(bounds(), const Rect.fromLTWH(0, 90, 360, 540));
    },
  );

  testWidgets(
    'full-screen picker removes the last selection and its live flag',
    (tester) async {
      final asset = photo('picker', 800);
      await tester.runAsync(() => cachePhoto(asset));
      final provider = DiptychAssetPickerProvider()..currentAssets = [asset];
      final delegate = DiptychAssetPickerBuilderDelegate(
        provider: provider,
        initialPermission: PermissionState.authorized,
        shouldRevertGrid: false,
      );
      addTearDown(delegate.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => delegate.viewAsset(context, 0, asset),
              child: const Text('打开'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('选择照片'), findsNothing);
      expect(find.text('完成').hitTestable(), findsOneWidget);
      await tester.tapAt(const Offset(240, 300));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('选择照片'));
      await tester.pumpAndSettle();
      expect(provider.selectedAssets, [asset]);
      expect(find.text('完成 (1)'), findsOneWidget);
      delegate.liveAssetIds.add(asset.id);
      await tester.tap(find.bySemanticsLabel('取消选择照片'));
      await tester.pumpAndSettle();
      expect(provider.selectedAssets, isEmpty);
      expect(delegate.liveAssetIds, isEmpty);
      expect(
        tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull,
      );
      await tester.tap(find.bySemanticsLabel('选择照片'));
      await tester.pumpAndSettle();
      expect(provider.selectedAssets, [asset]);
    },
  );
}
