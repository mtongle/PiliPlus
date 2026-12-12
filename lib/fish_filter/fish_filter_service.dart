/// 大肥鱼评论过滤 —— 服务端打分门面（方案 A）。
///
/// 流程：`ReplyGrpc.*List` 拿到整页 `ReplyInfo` → 收集成 [FishComment] →
/// 一次 POST `{endpoint}/v1/score`（最多 50 条/批）→ 按 `p_fish >= 阈值`
/// 记进折叠集合 → `ReplyItemGrpc` 渲染「已按 AI 评分折叠」占位行。
///
/// 设计约束：
/// - **不阻塞评论区**：`evaluatePage` 是 void，发出去就返回；分数回来时
///   `notifyListeners()`，折叠行自己重建。
/// - **失败静默**：超时/不可达/HTTP 错误一律放行（fail-open），并熔断 60s，
///   避免每页都卡一次连接超时；状态只反映在设置页。
/// - 独立 Dio 实例，不带 B 站 cookie / 账号拦截器。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:PiliPlus/fish_filter/fish_api_client.dart';
import 'package:PiliPlus/fish_filter/fish_comment.dart';
import 'package:PiliPlus/fish_filter/fish_correction_store.dart';
import 'package:PiliPlus/grpc/bilibili/main/community/reply/v1.pb.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter/foundation.dart';

class FishFilterService extends ChangeNotifier {
  FishFilterService._();

  static final FishFilterService instance = FishFilterService._();

  /// 端点没有默认值：未配置就是未配置（老用户 Hive 里已存的值不受影响）。
  static const String defaultEndpoint = '';

  /// 输入框占位提示：只是形状示例，不是可用默认值。
  static const String sampleEndpoint = 'http://<局域网 IP>:8790';

  /// 服务端换纯语义模型后重新校准前的保守默认值。
  static const double defaultThreshold = 0.90;

  /// 契约规定单批上限 50。
  static const int batchSize = 50;

  /// 徽章「接近阈值」橙色带的宽度（阈值往下这么多以内）。
  static const double warmBand = 0.15;

  static const Duration _breakerCooldown = Duration(seconds: 60);

  FishApiClient? _client;
  String? _clientKey;

  /// null = 本次运行还没打过包；true/false = 上次请求结果。
  bool? _reachable;
  String? _lastError;
  int? _lastLatencyMs;
  DateTime? _blockedUntil;

  /// rpid → p(fish)，避免同一评论重复请求。
  final Map<String, double> _scores = {};

  /// 命中的 rpid（渲染层据此折叠）。
  final Set<String> _folded = {};

  /// 用户指正：true = 强制折叠（指为鱼），false = 强制放行（指为真人）。
  /// 懒加载自 [FishCorrectionStore]；阈值重算与 `resetStats` 都不动它。
  final Map<String, bool> _overrides = {};
  bool _overridesLoaded = false;

  /// 正在请求中的 rpid，防止翻页重叠时重复提交。
  final Set<String> _inflight = {};

  int _evaluated = 0;
  int _foldedCount = 0;
  int _requestCount = 0;

  /// 当前这一页（评论流）参与打分的 rpid，用于「本页折叠 N 条」汇总。
  Set<String> _pageIds = const {};

  /// 「全部展开」临时开关：不改判定，只让折叠宿主强制渲染原文。
  bool _expandAll = false;

  /// 当前生效的折叠阈值（拖动滑块时以内存值为准，避免读回还没落盘的 Pref）。
  double? _thresholdLive;

  // ── 配置（全部来自本地设置）────────────────────────────────
  bool get enabled => Pref.fishFilterEnable;

  double get threshold => _thresholdLive ?? Pref.fishFilterThreshold;

  String get endpoint => _normalize(Pref.fishFilterEndpoint);

  String get apiKey => Pref.fishFilterApiKey.trim();

  bool get configured => enabled && endpoint.isNotEmpty;

  // ── 运行状态（设置页展示）──────────────────────────────────
  bool? get reachable => _reachable;

  String? get lastError => _lastError;

  int? get lastLatencyMs => _lastLatencyMs;

  int get evaluatedCount => _evaluated;

  int get foldedCount => _foldedCount;

  int get requestCount => _requestCount;

  /// 本页已提交打分的条数（含楼中楼）。
  int get pageTotal => _pageIds.length;

  /// 本页当前处于折叠态的条数（含用户指正，不受「全部展开」影响）。
  int get pageFolded => _pageIds
      .where((id) => _isFoldedId(id, respectExpandAll: false))
      .length;

  bool get expandAll => _expandAll;

  /// 熔断剩余秒数；没熔断时为 0。
  int get breakerRemainingSeconds {
    final left = _blockedUntil?.difference(DateTime.now()).inSeconds ?? 0;
    return left > 0 ? left : 0;
  }

  String get statusText {
    if (!enabled) return '未开启';
    if (endpoint.isEmpty) return '未配置端点';
    if (_reachable == null) return '未连接';
    if (_reachable == true) {
      return '服务可达${_lastLatencyMs == null ? '' : ' · ${_lastLatencyMs}ms'}';
    }
    final left = breakerRemainingSeconds;
    return '服务不可达${left > 0 ? '（$left s 后重试）' : ''}';
  }

  // ── 折叠判定（用户指正 > 阈值命中）─────────────────────────
  bool isFolded(ReplyInfo reply) => _isFoldedId(_id(reply));

  bool _isFoldedId(String id, {bool respectExpandAll = true}) {
    if (respectExpandAll && _expandAll) return false;
    _ensureOverrides();
    return _overrides[id] ?? _folded.contains(id);
  }

  double? scoreOf(ReplyInfo reply) => _scores[_id(reply)];

  /// 用户对这条评论的指正：true = 指为鱼，false = 指为真人，null = 没指正过。
  bool? overrideOf(ReplyInfo reply) {
    _ensureOverrides();
    return _overrides[_id(reply)];
  }

  /// 让可见的评论行重建一次（例如调试评分开关切换后立即生效）。
  void refresh() => notifyListeners();

  void resetStats() {
    _evaluated = 0;
    _foldedCount = 0;
    _requestCount = 0;
    _scores.clear();
    _folded.clear();
    _pageIds = const {};
    // 用户指正不清：那是人工标注，与「本次运行统计」无关
    notifyListeners();
  }

  /// 阈值改了以后按新阈值重算折叠集合（滑块拖动时实时调用）。
  void applyThreshold([double? value]) {
    // 拖动过程中 Pref 还没落盘，先用这个值驱动徽章与折叠
    if (value != null) _thresholdLive = value;
    final thr = threshold;
    final next = <String>{
      for (final e in _scores.entries)
        if (e.value >= thr) e.key,
    };
    // 折叠集合没变就不 setState（拖滑块会连续调用）
    if (setEquals(next, _folded)) {
      notifyListeners();
      return;
    }
    _folded
      ..clear()
      ..addAll(next);
    _foldedCount = _folded.length;
    notifyListeners();
  }

  /// 评分分布：`<0.5 / 0.5–0.7 / 0.7–0.85 / 0.85–0.95 / >=0.95` 五档计数。
  List<int> get scoreDistribution {
    final out = List<int>.filled(5, 0);
    for (final p in _scores.values) {
      if (p < 0.5) {
        out[0]++;
      } else if (p < 0.7) {
        out[1]++;
      } else if (p < 0.85) {
        out[2]++;
      } else if (p < 0.95) {
        out[3]++;
      } else {
        out[4]++;
      }
    }
    return out;
  }

  void toggleExpandAll() {
    _expandAll = !_expandAll;
    notifyListeners();
  }

  /// 端点/密钥改了以后丢掉旧的 Dio，下一次请求重建。
  void invalidateClient({bool resetStatus = true}) {
    _client = null;
    _clientKey = null;
    if (resetStatus) {
      _reachable = null;
      _lastError = null;
      _blockedUntil = null;
    }
    notifyListeners();
  }

  // ── 主入口：整页收集 → fire-and-forget 打分 ─────────────────
  /// 不会抛异常、不会让调用方 await；未开启/未配置时零开销。
  ///
  /// [trackPage] 只有评论流主列表（含折叠列表续页）传 true：那里的数字才是
  /// 汇总行要展示的「本页」。
  void evaluatePage(
    Iterable<ReplyInfo> roots, {
    String? title,
    bool trackPage = false,
  }) {
    if (!configured) return;
    try {
      final page = trackPage ? roots.toList() : null;
      final comments = _collect(roots, title);
      if (page != null) _recordPage(page);
      if (comments.isEmpty) return;
      unawaited(_scoreAll(comments));
    } catch (e) {
      debugPrint('FishFilter: 收集评论失败，本页放行 —— $e');
    }
  }

  void _recordPage(List<ReplyInfo> roots) {
    final ids = <String>{};
    void visit(ReplyInfo r) {
      if (!ids.add(_id(r))) return;
      for (final sub in r.replies) {
        visit(sub);
      }
    }

    for (final r in roots) {
      visit(r);
    }
    _pageIds = ids;
    notifyListeners();
  }

  List<FishComment> _collect(Iterable<ReplyInfo> roots, String? title) {
    final byId = <String, ReplyInfo>{};
    void visit(ReplyInfo r) {
      final id = r.id.toString();
      if (byId.containsKey(id)) return;
      byId[id] = r;
      for (final sub in r.replies) {
        visit(sub);
      }
    }

    for (final r in roots) {
      visit(r);
    }

    final t = title ?? '';
    final out = <FishComment>[];
    for (final r in byId.values) {
      final text = r.content.message;
      if (text.trim().isEmpty) continue;
      final id = r.id.toString();
      if (_scores.containsKey(id) || _inflight.contains(id)) continue;
      final parentId = r.parent.toString();
      final parent = (parentId != '0' && parentId != id) ? byId[parentId] : null;
      out.add(FishComment(
        id: id,
        text: text,
        videoTitle: t,
        parentText: parent?.content.message ?? '',
        parentUname: parent?.member.name ?? '',
      ));
    }
    return out;
  }

  Future<void> _scoreAll(List<FishComment> comments) async {
    _inflight.addAll(comments.map((c) => c.id));
    final touchesPage = comments.any((c) => _pageIds.contains(c.id));
    try {
      for (var i = 0; i < comments.length; i += batchSize) {
        if (_breakerOpen) break;
        final batch =
            comments.sublist(i, math.min(i + batchSize, comments.length));
        final scores = await _post(batch);
        if (scores == null) break;
        final thr = threshold;
        var newlyFolded = 0;
        for (final c in batch) {
          final p = scores[c.id];
          if (p == null) continue; // 服务端单条失败 → 当放行
          _scores[c.id] = p;
          if (p >= thr && _folded.add(c.id)) newlyFolded++;
        }
        _evaluated += batch.length;
        _foldedCount += newlyFolded;
        // 折叠状态变了才需要刷新可见行
        if (newlyFolded > 0) notifyListeners();
      }
      if (_scores.length > 20000) _scores.clear();
    } finally {
      _inflight.removeAll(comments.map((c) => c.id));
      // 本页汇总行要知道「这一页最后折了几条」（含 0 条的情况）
      if (touchesPage) notifyListeners();
    }
  }

  // ── HTTP ───────────────────────────────────────────────────
  FishApiClient _api() {
    final ep = endpoint;
    final key = '$ep\u0000$apiKey';
    if (_client != null && _clientKey == key) return _client!;
    _clientKey = key;
    _client = FishApiClient(endpoint: ep, apiKey: apiKey);
    return _client!;
  }

  bool get _breakerOpen {
    final until = _blockedUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  /// 返回 id → p(fish)；失败返回 null（并记录状态 + 熔断）。
  Future<Map<String, double>?> _post(List<FishComment> batch) async {
    if (_breakerOpen) return null;
    try {
      final res = await _api().score(batch);
      _requestCount++;
      _markOk(res.latencyMs);
      return res.scores;
    } catch (e) {
      _markDown(e is FishApiException ? e.message : '$e');
      return null;
    }
  }

  void _markOk(int ms) {
    _reachable = true;
    _lastError = null;
    _lastLatencyMs = ms;
    _blockedUntil = null;
  }

  void _markDown(String error) {
    _reachable = false;
    _lastError = error;
    _blockedUntil = DateTime.now().add(_breakerCooldown);
    debugPrint('FishFilter: 服务不可用（$error），60s 内跳过');
  }

  // ── 设置页：连接测试 ────────────────────────────────────────
  /// 空批 POST /v1/score，失败再试 GET /health。
  ///
  /// [endpoint] / [apiKey] 是设置页输入框里**当前**的内容（可能还没保存）：
  /// 传了就用临时客户端去测，不动已保存端点的客户端缓存与熔断。
  Future<({bool ok, String message})> testConnection({
    String? endpoint,
    String? apiKey,
  }) async {
    final pooled = endpoint == null && apiKey == null;
    final ep = _normalize(endpoint ?? this.endpoint);
    final key = (apiKey ?? this.apiKey).trim();
    if (ep.isEmpty) return (ok: false, message: '未填写服务端点');
    final client = pooled ? _api() : FishApiClient(endpoint: ep, apiKey: key);
    final r = await client.probe();
    if (r.ok) {
      _markOk(r.latencyMs);
    } else if (pooled) {
      // 测的就是已保存的端点，才值得熔断
      _markDown(r.message);
    }
    notifyListeners();
    return (ok: r.ok, message: r.message);
  }

  // ── 用户指正（P1-2）：记录 + 立刻生效 + 可撤销 ──────────────
  /// 记录一次指正并立刻生效：`isFish == true` 折叠，false 展开。
  ///
  /// 记录里的 `judgment` 存的是**系统当时的判断**（与指正方向相反），
  /// 所以写盘时取反。
  Future<void> applyCorrection(ReplyInfo reply, {required bool isFish}) async {
    final id = _id(reply);
    await FishCorrectionStore.record(
      rpid: id,
      text: reply.content.message,
      folded: !isFish,
      pFish: _scores[id],
    );
    setOverride(id, isFish);
  }

  /// 撤销指正：删本地记录 + 回落到阈值判定。
  Future<void> clearCorrection(ReplyInfo reply) async {
    final id = _id(reply);
    await FishCorrectionStore.remove(id);
    setOverride(id, null);
  }

  void setOverride(String rpid, bool? folded) {
    final before = _overrides[rpid];
    if (folded == null) {
      _overrides.remove(rpid);
    } else {
      _overrides[rpid] = folded;
    }
    if (before == folded) return;
    notifyListeners();
  }

  /// 清空本地记录后让内存里的指正一起失效。
  void reloadCorrections() {
    _overrides.clear();
    _overridesLoaded = false;
    _ensureOverrides();
    notifyListeners();
  }

  /// 启动时把历史纠正载入内存；Hive 还没 init 时静默跳过，下次再试。
  void _ensureOverrides() {
    if (_overridesLoaded) return;
    try {
      for (final c in FishCorrectionStore.all().values) {
        // 记录里的 folded 是当时系统的判断，指正方向是反面
        _overrides[c.rpid] = !c.folded;
      }
      _overridesLoaded = true;
    } catch (e) {
      debugPrint('FishFilter: 纠正记录加载失败 —— $e');
    }
  }

  static String _id(ReplyInfo r) => r.id.toString();

  static String _normalize(String raw) => FishApiClient.normalize(raw);
}
