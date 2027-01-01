import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/content_filter.dart';
import '../../../core/utils/error_message.dart';
import '../../../core/utils/image_format.dart';
import '../../../core/utils/submission_id.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/detail_provider.dart';
import '../../../data/repositories/review_repository.dart';
import '../../widgets/policy_links.dart';
import '../../widgets/rating_bar.dart';
import '../auth/login_screen.dart';

/// 고른 사진 한 장.
///
/// 선택기가 준 파일은 이름이 같은 사진을 다시 고르면 덮어써지므로, 고른 직후에 읽은
/// 내용을 들고 있는다. 올린 주소도 사진마다 기억해 다시 등록할 때 또 올리지 않는다.
class _Photo {
  _Photo(this.bytes, this.format);
  final Uint8List bytes;
  final ImageFormat format;

  /// 올린 사람의 id → 주소. 탈퇴하면 그 사람이 올린 사진이 지워지므로, 다른 계정으로
  /// 바꿔 로그인했으면 새로 올린다.
  final uploadedUrls = <String, String>{};
}

class ReviewScreen extends ConsumerStatefulWidget {
  const ReviewScreen({super.key, required this.carWashId});

  final String carWashId;

  @override
  ConsumerState<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends ConsumerState<ReviewScreen> {
  int _scoreClean = 0;
  int _scoreFacility = 0;
  int _scorePrice = 0;
  final _contentController = TextEditingController();
  bool _isSubmitting = false;
  final List<_Photo> _photos = [];
  final _submissionId = SubmissionId();

  @override
  void initState() {
    super.initState();
    // 로그인 직후 프로필을 만들지 못했으면 등록하기 전에 다시 시도해 둔다.
    if (ref.read(userNicknameProvider).hasError) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.invalidate(userNicknameProvider);
      });
    }
  }

  @override
  void dispose() {
    _contentController.dispose();
    super.dispose();
  }

  static const _maxPhotos = 2;

  void _notify(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));

  // ── 이미지 선택 ────────────────────────────────────────────────────────────
  Future<void> _pickImages() async {
    if (_photos.length >= _maxPhotos) return;

    // 시스템 사진 선택기는 고른 사진만 앱에 넘기므로 사진 권한이 필요 없다.
    final List<XFile> picked;
    try {
      picked = await ImagePicker().pickMultiImage(
        limit: _maxPhotos,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 85,
        // iOS는 이 값이 true(기본)면 사진 보관함 권한을 묻는다. Android는 쓰지 않는다.
        requestFullMetadata: false,
      );
    } catch (e) {
      // 연달아 눌러 선택기가 이미 떠 있는 경우 등
      debugPrint('사진 선택 실패: $e');
      return;
    }

    // 선택기는 이름이 같은 사진을 한 파일에 겹쳐 저장한다. 한 번에 골랐으면 앞 사진은
    // 이미 사라졌으므로 같은 사진을 두 번 넣지 않고 알린다.
    final paths = {for (final file in picked) file.path};
    final photos = <_Photo>[];
    var unsupported = false;
    for (final path in paths) {
      try {
        final bytes = await XFile(path).readAsBytes();
        final format = ImageFormat.of(bytes);
        if (format == null) {
          unsupported = true;
        } else {
          photos.add(_Photo(bytes, format));
        }
      } catch (e) {
        debugPrint('사진 읽기 실패: $e');
        unsupported = true;
      }
    }
    if (!mounted || picked.isEmpty) return;

    final room = _maxPhotos - _photos.length;
    setState(() => _photos.addAll(photos.take(room)));
    if (unsupported) {
      _notify('이 사진은 첨부할 수 없어요. JPG나 PNG 사진을 골라 주세요.');
    } else if (paths.length < picked.length) {
      _notify('이름이 같은 사진은 한 장만 담겼어요. 다른 한 장은 따로 추가해 주세요.');
    } else if (photos.length > room) {
      _notify('이미지는 최대 2장까지 첨부 가능해요');
    }
  }

  // ── Supabase Storage 업로드 ────────────────────────────────────────────────
  Future<List<String>> _uploadImages(String userId) async {
    final bucket =
        ref.read(supabaseClientProvider).storage.from('review-images');
    final urls = <String>[];
    // 올리는 동안 사진을 빼도 지금 보내는 목록은 바뀌지 않게 복사해 쓴다.
    for (final photo in [..._photos]) {
      var url = photo.uploadedUrls[userId];
      if (url == null) {
        final path = '${widget.carWashId}/'
            '${DateTime.now().microsecondsSinceEpoch}.${photo.format.extension}';
        await bucket.uploadBinary(
          path,
          photo.bytes,
          fileOptions: FileOptions(contentType: photo.format.contentType),
        );
        url = photo.uploadedUrls[userId] = bucket.getPublicUrl(path);
      }
      urls.add(url);
    }
    return urls;
  }

  /// 리뷰에 함께 저장할 닉네임. 프로필이 아직 없으면 여기서 다시 만든다.
  Future<String> _nickname() async {
    if (ref.read(userNicknameProvider).hasError) {
      ref.invalidate(userNicknameProvider);
    }
    try {
      final nickname = await ref.read(userNicknameProvider.future);
      return nickname ?? '익명';
    } catch (_) {
      return '익명';
    }
  }

  /// 쓴 내용은 이 화면에 남는다. 로그인 창이 닫히면 이어서 등록하면 된다.
  void _askLogin() {
    // 창이 닫힐 때 자판이 다시 올라와 등록 버튼을 가리지 않게 한다.
    FocusManager.instance.primaryFocus?.unfocus();
    showLoginBottomSheet(context, message: reviewLoginMessage);
  }

  // ── 제출 ──────────────────────────────────────────────────────────────────
  Future<void> _submit() async {
    if (_isSubmitting) return;
    if (_scoreClean == 0 || _scoreFacility == 0 || _scorePrice == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('모든 항목의 별점을 선택해주세요.')),
      );
      return;
    }
    if (_contentController.text.trim().length < 10) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('리뷰는 10자 이상 입력해주세요.')),
      );
      return;
    }
    // App Store 심사 지침 1.2는 부적절한 글을 올리기 전에 거르는 방법을 요구한다.
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        hasBannedWord(_contentController.text)) {
      _notify('욕설이 들어 있어 등록할 수 없어요. 고친 뒤 다시 눌러 주세요.');
      return;
    }

    setState(() => _isSubmitting = true);
    final client = ref.read(supabaseClientProvider);
    try {
      final userId = await signedInUserId(client);
      if (!mounted) return;
      if (userId == null) {
        _askLogin();
        return;
      }
      // 이미지 업로드
      final imageUrls = await _uploadImages(userId);
      final nickname = await _nickname();
      if (!mounted) return;
      final content = _contentController.text.trim();

      final repo = ReviewRepository(client);
      await repo.create(
        id: _submissionId.forContent([
          userId,
          _scoreClean,
          _scoreFacility,
          _scorePrice,
          content,
          imageUrls,
        ]),
        carWashId: widget.carWashId,
        userId: userId,
        nickname: nickname,
        scoreClean: _scoreClean,
        scoreFacility: _scoreFacility,
        scorePrice: _scorePrice,
        content: content,
        imageUrls: imageUrls,
      );
      if (mounted) {
        // 아래에 있는 상세 화면이 방금 쓴 리뷰를 다시 읽게 한다.
        ref.invalidate(reviewListProvider(widget.carWashId));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('리뷰가 등록되었습니다.')),
        );
        context.pop();
      }
    } catch (e) {
      if (!mounted) return;
      if (client.auth.currentUser == null) {
        // 사진을 올리는 도중에 로그인이 풀렸다.
        _askLogin();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('리뷰를 등록하지 못했어요. ${userErrorMessage(e)}'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('리뷰 작성')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── 별점 선택 ─────────────────────────────────────
            Text('별점', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            _ScoreRow(
              label: '청결도',
              score: _scoreClean,
              onChanged: (v) => setState(() => _scoreClean = v),
            ),
            _ScoreRow(
              label: '시설',
              score: _scoreFacility,
              onChanged: (v) => setState(() => _scoreFacility = v),
            ),
            _ScoreRow(
              label: '가격대비',
              score: _scorePrice,
              onChanged: (v) => setState(() => _scorePrice = v),
            ),
            const SizedBox(height: 24),

            // ── 리뷰 내용 ─────────────────────────────────────
            Text('리뷰 내용', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            TextField(
              controller: _contentController,
              maxLines: 6,
              maxLength: 500,
              decoration: const InputDecoration(
                hintText: '세차장 이용 후기를 작성해주세요.\n(베이 상태, 청결도, 편의시설 등)',
              ),
            ),
            const SizedBox(height: 24),

            // ── 사진 첨부 ─────────────────────────────────────
            Text('사진 첨부', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            const Text(
              '최대 2장',
              style: TextStyle(
                  fontSize: 12, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 80,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  // 선택된 이미지 미리보기
                  ..._photos.map((photo) => _ImagePreview(
                        bytes: photo.bytes,
                        onRemove: () =>
                            setState(() => _photos.remove(photo)),
                      )),
                  // 추가 버튼 (최대 2장)
                  if (_photos.length < _maxPhotos)
                    Semantics(
                      button: true,
                      child: GestureDetector(
                        onTap: _pickImages,
                        child: Container(
                          width: 80,
                          height: 80,
                          margin: const EdgeInsets.only(right: 8),
                          decoration: BoxDecoration(
                            border: Border.all(color: AppTheme.divider),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.add_photo_alternate_outlined,
                                  color: AppTheme.textSecondary),
                              SizedBox(height: 4),
                              Text('사진 추가',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: AppTheme.textSecondary,
                                  )),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            const Center(child: ReviewPolicyText()),
            const SizedBox(height: 10),

            // ── 제출 버튼 ─────────────────────────────────────
            ElevatedButton(
              onPressed: _isSubmitting ? null : _submit,
              child: _isSubmitting
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    )
                  : const Text('리뷰 등록'),
            ),
          ],
        ),
      ),
    );
  }

}

// ── 항목별 별점 행 ────────────────────────────────────────────────────────────
class _ScoreRow extends StatelessWidget {
  const _ScoreRow({
    required this.label,
    required this.score,
    required this.onChanged,
  });

  final String label;
  final int score;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 64,
          child: Text(label, style: const TextStyle(fontSize: 14)),
        ),
        InteractiveRatingBar(
          initialRating: score.toDouble(),
          size: 28,
          semanticLabel: label,
          onRatingChanged: (r) => onChanged(r.round()),
        ),
        const SizedBox(width: 8),
        Text(
          score == 0 ? '-' : '$score점',
          style: const TextStyle(fontSize: 13, color: AppTheme.textSecondary),
        ),
      ],
    );
  }
}

// ── 이미지 미리보기 위젯 ──────────────────────────────────────────────────────
class _ImagePreview extends StatelessWidget {
  const _ImagePreview({required this.bytes, required this.onRemove});

  final Uint8List bytes;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Container(
          width: 80,
          height: 80,
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            image: DecorationImage(
              image: ResizeImage(MemoryImage(bytes), width: 240),
              fit: BoxFit.cover,
            ),
          ),
        ),
        Positioned(
          top: 2,
          right: 10,
          child: Semantics(
            label: '사진 삭제',
            button: true,
            child: GestureDetector(
              onTap: onRemove,
              child: Container(
                width: 20,
                height: 20,
                decoration: const BoxDecoration(
                  color: Colors.black54,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.close, size: 14, color: Colors.white),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
