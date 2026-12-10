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
import 'package:PiliPlus/grpc/bilibili/main/community/reply/v1.pb.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter/foundation.dart';

class FishFilterService extends ChangeNotifier {
  FishFilterService._();

  static final FishFilterService instance = FishFilterService._();

  /// 用户家服务器（docker compose 部署），设置页可改。
  static const String defaultEndpoint = 'http://192.168.0.111:8790';

  /// 服务端换纯语义模型后重新校准前的保守默认值。
  static const double defaultThreshold = 0.90;

  /// 契约规定单批上限 50。
  static const int batchSize = 50;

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

  /// 正在请求中的 rpid，防止翻页重叠时重复提交。
  final Set<String> _inflight = {};

  int _evaluated = 0;
  int _foldedCount = 0;
  int _requestCount = 0;

  // ── 配置（全部来自本地设置）────────────────────────────────
  bool get enabled => Pref.fishFilterEnable;

  double get threshold => Pref.fishFilterThreshold;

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

  String get statusText {
    if (!enabled) return '未开启';
    if (endpoint.isEmpty) return '未配置端点';
    if (_reachable == null) return '未测试';
    if (_reachable == true) {
      return '服务可达${_lastLatencyMs == null ? '' : ' · ${_lastLatencyMs}ms'}';
    }
    final left = _blockedUntil?.difference(DateTime.now()).inSeconds ?? 0;
    return '服务不可达${left > 0 ? '（$left s 后重试）' : ''}';
  }

  bool isFolded(ReplyInfo reply) => _folded.contains(reply.id.toString());

  double? scoreOf(ReplyInfo reply) => _scores[reply.id.toString()];

  /// 让可见的评论行重建一次（例如调试评分开关切换后立即生效）。
  void refresh() => notifyListeners();

  void resetStats() {
    _evaluated = 0;
    _foldedCount = 0;
    _requestCount = 0;
    _scores.clear();
    _folded.clear();
    notifyListeners();
  }

  /// 端点/密钥改了以后丢掉旧的 Dio，下一次请求重建。
  void invalidateClient() {
    _client = null;
    _clientKey = null;
    _reachable = null;
    _lastError = null;
    _blockedUntil = null;
    notifyListeners();
  }

  // ── 主入口：整页收集 → fire-and-forget 打分 ─────────────────
  /// 不会抛异常、不会让调用方 await；未开启/未配置时零开销。
  void evaluatePage(Iterable<ReplyInfo> roots, {String? title}) {
    if (!configured) return;
    try {
      final comments = _collect(roots, title);
      if (comments.isEmpty) return;
      unawaited(_scoreAll(comments));
    } catch (e) {
      debugPrint('FishFilter: 收集评论失败，本页放行 —— $e');
    }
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
  Future<({bool ok, String message})> testConnection() async {
    if (endpoint.isEmpty) return (ok: false, message: '未填写端点 URL');
    final r = await _api().probe();
    if (r.ok) {
      _markOk(r.latencyMs);
    } else {
      _markDown(r.message);
    }
    notifyListeners();
    return (ok: r.ok, message: r.message);
  }
  static String _normalize(String raw) => FishApiClient.normalize(raw);
}
