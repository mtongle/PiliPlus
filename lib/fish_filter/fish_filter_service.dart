/// 大肥鱼评论过滤（离线版）—— 服务门面。
///
/// 设计要点（对应 REPORT.md §1.2 的 hook 分析）：
/// - 在 `ReplyGrpc.mainList/detailList/foldList/dialogList` 拿到整页
///   `ReplyInfo` 之后、返回 controller 之前，一次性批量打分；
/// - **不删评论**：只把 rpid 记进 `_folded`，由 `ReplyItemGrpc` 渲染成
///   「已按 AI 评分折叠」占位行（点开可展开），评论数与分页语义都不变；
/// - 状态全在内存：模型只加载一次（~590KB JSON），单条打分 ~0.1ms；
/// - fail-open：模型/资产加载失败、特征抛异常都直接放行。
library;

import 'package:PiliPlus/fish_filter/bagu.dart';
import 'package:PiliPlus/fish_filter/features.dart';
import 'package:PiliPlus/fish_filter/fish_comment.dart';
import 'package:PiliPlus/fish_filter/lgb_scorer.dart';
import 'package:PiliPlus/grpc/bilibili/main/community/reply/v1.pb.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

class FishFilterService extends ChangeNotifier {
  FishFilterService._();

  static final FishFilterService instance = FishFilterService._();

  static const String assetModel = 'assets/fish/fish_lgb.json';
  static const String assetWordlist = 'assets/fish/bagu_wordlist.json';

  /// 默认阈值：REPORT.md §5.4 建议 0.95（0.90 时人类误伤 2.9%）。
  static const double defaultThreshold = 0.95;

  LgbScorer? _scorer;
  Future<void>? _loadFuture;
  bool _loadFailed = false;

  /// rpid → p(fish)，仅用于展示/调试。
  final Map<int, double> _scores = {};

  /// 命中的 rpid（渲染层据此折叠）。
  final Set<int> _folded = {};

  int _evaluated = 0;
  int _foldedCount = 0;

  bool get isLoaded => _scorer != null;
  bool get loadFailed => _loadFailed;
  int get evaluatedCount => _evaluated;
  int get foldedCount => _foldedCount;
  int get treeCount => _scorer?.treeCount ?? 0;

  bool get enabled => Pref.fishFilterEnable;

  double get threshold => Pref.fishFilterThreshold;

  bool isFolded(ReplyInfo reply) => _folded.contains(reply.id.toInt());

  double? scoreOf(ReplyInfo reply) => _scores[reply.id.toInt()];

  void resetStats() {
    _evaluated = 0;
    _foldedCount = 0;
    _scores.clear();
    _folded.clear();
    notifyListeners();
  }

  Future<void> ensureLoaded() {
    if (_scorer != null || _loadFailed) return Future<void>.value();
    return _loadFuture ??= _load();
  }

  Future<void> _load() async {
    try {
      BaguLexicon.loadFromJsonString(await rootBundle.loadString(assetWordlist));
      _scorer = LgbScorer.fromJsonString(await rootBundle.loadString(assetModel));
      debugPrint(
        'FishFilter: 模型已加载 ${_scorer!.treeCount} 棵树 / '
        '${_scorer!.featureCount} 维',
      );
    } catch (e, st) {
      _loadFailed = true;
      debugPrint('FishFilter: 资产加载失败，功能降级为放行 —— $e\n$st');
    }
  }

  /// 把整页评论（含楼中楼）批量打分并标记折叠。
  ///
  /// [title] 是视频标题，用于 ctx_title_* 三维；没传就按 0 处理。
  Future<void> evaluatePage(
    Iterable<ReplyInfo> roots, {
    String? title,
  }) async {
    if (!enabled) return;
    try {
      await ensureLoaded();
      final scorer = _scorer;
      if (scorer == null) return;

      // 1) 展开整页（主楼 + 楼中楼），按 rpid 建索引
      final byId = <int, ReplyInfo>{};
      void collect(ReplyInfo r) {
        final id = r.id.toInt();
        if (byId.containsKey(id)) return;
        byId[id] = r;
        for (final sub in r.replies) {
          collect(sub);
        }
      }

      for (final r in roots) {
        collect(r);
      }
      if (byId.isEmpty) return;

      // 2) 逐条打分：父评文本从页内索引里取（楼中楼才有父评）
      final thr = threshold;
      final t = title ?? '';
      var newlyFolded = 0;
      for (final r in byId.values) {
        final parentId = r.parent.toInt();
        final parent = (parentId != 0 && parentId != r.id.toInt())
            ? byId[parentId]
            : null;
        final comment = FishComment(
          id: r.id.toInt(),
          text: r.content.message,
          uname: r.member.name,
          level: r.member.level.toInt(),
          videoTitle: t,
          parentText: parent?.content.message ?? '',
          parentUname: parent?.member.name ?? '',
        );
        final p = scorer.predict(FishFeatures.vector(comment));
        _scores[comment.id] = p;
        if (p >= thr && _folded.add(comment.id)) {
          newlyFolded++;
        }
      }
      _evaluated += byId.length;
      _foldedCount += newlyFolded;

      // 3) 防止长会话内存膨胀（折叠集合保留，分数只是展示用）
      if (_scores.length > 20000) {
        _scores.clear();
      }
      notifyListeners();
    } catch (e, st) {
      // fail-open：打分失败就当没开
      debugPrint('FishFilter: 打分异常，本页放行 —— $e\n$st');
    }
  }
}
