import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../constants/app_theme.dart';
import '../providers/auth_provider.dart';
import '../services/draft_service.dart';
import '../services/topic_service.dart';
import '../services/transfer_keep_alive.dart';

/// 话题发帖页：独立页面，仅编辑文字内容。
class TopicPostScreen extends ConsumerStatefulWidget {
  final String topicId;
  final String topicTitle;

  const TopicPostScreen({
    super.key,
    required this.topicId,
    required this.topicTitle,
  });

  @override
  ConsumerState<TopicPostScreen> createState() => _TopicPostScreenState();
}

class _TopicPostScreenState extends ConsumerState<TopicPostScreen> {
  final _contentController = TextEditingController();
  final _service = TopicService();
  bool _isSaving = false;
  bool _isSavingDraft = false;
  String? _loadedDraft;
  String? _postId;
  bool _loadingDraft = true;
  late final String _draftKey;
  bool _isExitDialogShowing = false;
  bool _hasPublishedSuccessfully = false;

  bool get _hasChanges {
    if (_hasPublishedSuccessfully) return false;
    final current = _contentController.text.trim();
    if (_loadedDraft != null) {
      return current != _loadedDraft;
    }
    return current.isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    _draftKey = '${ref.read(currentUserRoleProvider)}_${widget.topicId}';
    _loadDraft();
  }

  Future<void> _loadDraft() async {
    try {
      final draft = await DraftService.loadTopicPost(_draftKey);
      if (!mounted || draft == null) return;
      _contentController.text = draft.content;
      _loadedDraft = draft.content.trim();
      _postId = draft.id;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('草稿读取失败，请重新打开')));
        Navigator.pop(context);
      }
    } finally {
      if (mounted) setState(() => _loadingDraft = false);
    }
  }

  Future<void> _persist(String content, {bool publishing = false}) async {
    if (_loadedDraft != content) _postId = null;
    if (publishing) {
      _postId ??=
          'p_${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(1 << 32)}';
    }
    await DraftService.saveTopicPost(_draftKey, content, id: _postId);
    _loadedDraft = content;
  }

  @override
  void dispose() {
    _contentController.dispose();
    super.dispose();
  }

  Future<void> _handleSaveDraft() async {
    final content = _contentController.text.trim();
    if (content.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请输入帖子内容后再保存草稿')));
      return;
    }

    setState(() => _isSavingDraft = true);
    try {
      await _persist(content);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('草稿已保存')));
    } catch (e) {
      debugPrint('保存草稿失败: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('保存草稿失败，请重试'),
          backgroundColor: AppTheme.dangerColor,
        ),
      );
    } finally {
      if (mounted) setState(() => _isSavingDraft = false);
    }
  }

  Future<void> _handlePublish() async {
    final content = _contentController.text.trim();
    if (content.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请输入帖子内容')));
      return;
    }

    final currentUser = ref.read(currentUserProvider);
    if (currentUser == null) return;

    setState(() => _isSaving = true);
    final lease = await TransferKeepAlive.acquire(
      title: 'Diptych 话题发帖',
      content: '正在发布帖子内容...',
      maxProgress: 1,
      progress: 0,
    );

    var persisted = false;
    try {
      await _persist(content, publishing: true);
      persisted = true;
      await _service.createPost(
        widget.topicId,
        currentUser.uid,
        content,
        id: _postId!,
      );
      try {
        await DraftService.clearTopicPost(_draftKey);
      } catch (error) {
        debugPrint('帖子已发布，清理本地草稿失败: $error');
      }
      _hasPublishedSuccessfully = true;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('发布成功'),
          backgroundColor: AppTheme.primaryColor,
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      debugPrint('发布帖子失败: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(persisted ? '发布失败，草稿已保留，请重试' : '草稿未能保存，请检查存储空间后重试'),
          backgroundColor: AppTheme.dangerColor,
        ),
      );
    } finally {
      await lease.release();
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _handleBackPress() async {
    if (_isSaving || _isSavingDraft) return;
    if (!_hasChanges) {
      Navigator.of(context).pop();
      return;
    }
    if (_isExitDialogShowing || !mounted) return;
    _isExitDialogShowing = true;
    try {
      final shouldPop = await _showExitConfirmDialog();
      if (shouldPop && mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      _isExitDialogShowing = false;
    }
  }

  Future<bool> _showExitConfirmDialog() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出发帖'),
        content: const Text('当前内容尚未发布，是否保留草稿？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('取消'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppTheme.dangerColor),
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('放弃'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppTheme.primaryColor),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              '保留草稿',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );

    if (result == null) {
      return false;
    }

    if (result == true) {
      final content = _contentController.text.trim();
      if (content.isNotEmpty) {
        try {
          await _persist(content);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('草稿已保存'),
                backgroundColor: AppTheme.primaryColor,
              ),
            );
          }
        } catch (_) {
          if (mounted)
            ScaffoldMessenger.of(context)
                .showSnackBar(const SnackBar(content: Text('草稿保存失败，请重试')));
          return false;
        }
      }
      return true;
    } else {
      await DraftService.clearTopicPost(_draftKey);
      return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        await _handleBackPress();
      },
      child: Scaffold(
        backgroundColor: AppTheme.backgroundColor,
        appBar: AppBar(
          leading: BackButton(onPressed: _handleBackPress),
          title: const Text('写回复'),
          actions: [
            TextButton(
              onPressed: _loadingDraft || _isSavingDraft || _isSaving
                  ? null
                  : _handleSaveDraft,
              child: _isSavingDraft
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('存草稿'),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 16, left: 4),
              child: FilledButton(
                onPressed: _loadingDraft || _isSaving || _isSavingDraft
                    ? null
                    : _handlePublish,
                style: FilledButton.styleFrom(minimumSize: const Size(72, 42)),
                child: _isSaving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text(
                        '发布',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
              ),
            ),
          ],
        ),
        body: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: AppTheme.accentSurface,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '正在聊',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.accentColor,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          widget.topicTitle,
                          style: const TextStyle(
                            fontSize: 17,
                            height: 1.5,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  SelectionContainer.disabled(
                    child: TextField(
                      controller: _contentController,
                      autofocus: true,
                      readOnly: _loadingDraft || _isSaving,
                      minLines: 12,
                      maxLines: null,
                      scrollPhysics: const NeverScrollableScrollPhysics(),
                      style: const TextStyle(
                        fontSize: 16,
                        height: 1.8,
                        color: AppTheme.textPrimary,
                      ),
                      contextMenuBuilder: (context, editableTextState) =>
                          AdaptiveTextSelectionToolbar.buttonItems(
                            anchors: editableTextState.contextMenuAnchors,
                            buttonItems:
                                editableTextState.contextMenuButtonItems,
                          ),
                      decoration: const InputDecoration(
                        hintText: '写下你的想法…',
                        contentPadding: EdgeInsets.all(20),
                        fillColor: AppTheme.surfaceColor,
                        filled: true,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
