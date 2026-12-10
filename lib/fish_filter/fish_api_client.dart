/// `fish-detector` 的瘦 HTTP 客户端（纯 Dart，不依赖 Flutter / Pref）。
///
/// 单独抽出来是为了能被 `dart run` 直接跑协议测试（见 FISH_FILTER.md）。
library;

import 'dart:math' as math;

import 'package:PiliPlus/fish_filter/fish_comment.dart';
import 'package:dio/dio.dart';

class FishScoreResult {
  const FishScoreResult(this.scores, this.latencyMs);

  /// id → p(fish)；服务端没返回的 id 不在表里（调用方当放行）。
  final Map<String, double> scores;
  final int latencyMs;
}

class FishApiException implements Exception {
  FishApiException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

class FishApiClient {
  FishApiClient({
    required String endpoint,
    required String apiKey,
    Duration connectTimeout = const Duration(seconds: 2),
    Duration receiveTimeout = const Duration(seconds: 5),
  })  : endpoint = normalize(endpoint),
        apiKey = apiKey.trim(),
        _total = connectTimeout + receiveTimeout {
    _dio = Dio(
      BaseOptions(
        baseUrl: this.endpoint,
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        headers: const {'accept': 'application/json'},
        validateStatus: (s) => s != null && s >= 200 && s < 300,
      ),
    );
  }

  final String endpoint;
  final String apiKey;
  final Duration _total;
  late final Dio _dio;

  Map<String, String> get _headers => {
        Headers.contentTypeHeader: Headers.jsonContentType,
        if (apiKey.isNotEmpty) 'X-API-Key': apiKey,
      };

  /// 批量打分。失败抛 [FishApiException]。
  Future<FishScoreResult> score(List<FishComment> comments) async {
    final sw = Stopwatch()..start();
    try {
      final res = await _dio
          .post<dynamic>(
            '/v1/score',
            data: {
              'comments': [for (final c in comments) c.toJson()],
            },
            options: Options(headers: _headers),
          )
          .timeout(_total);
      sw.stop();
      return FishScoreResult(_parse(res.data), sw.elapsedMilliseconds);
    } on DioException catch (e) {
      throw FishApiException(describe(e), e);
    } on FishApiException {
      rethrow;
    } catch (e) {
      throw FishApiException('$e', e);
    }
  }

  /// 连通性探测：先空批 POST，再退回 GET /health。
  Future<({bool ok, String message, int latencyMs})> probe() async {
    final sw = Stopwatch()..start();
    try {
      final res = await _dio
          .post<dynamic>(
            '/v1/score',
            data: const {'comments': []},
            options: Options(headers: _headers),
          )
          .timeout(_total);
      sw.stop();
      final ok = res.data is Map && (res.data as Map)['results'] is List;
      return (
        ok: true,
        message: ok
            ? '连通正常 · ${sw.elapsedMilliseconds}ms'
            : '连通但响应格式异常（缺 results 数组）',
        latencyMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      final first = e is FishApiException ? e.message : describe(e);
      try {
        final h = await _dio.get<dynamic>('/health').timeout(_total);
        sw.stop();
        return (
          ok: true,
          message: '/health 可达 · HTTP ${h.statusCode}（空批 /v1/score 失败：$first）',
          latencyMs: sw.elapsedMilliseconds,
        );
      } catch (_) {
        return (ok: false, message: first, latencyMs: sw.elapsedMilliseconds);
      }
    }
  }

  Map<String, double> _parse(dynamic data) {
    final results = data is Map ? data['results'] : null;
    if (results is! List) {
      throw FishApiException('响应缺少 results 数组：${_snippet(data)}');
    }
    final out = <String, double>{};
    for (final r in results) {
      if (r is! Map) continue;
      final id = r['id']?.toString();
      final p = r['p_fish'];
      if (id == null || p is! num) continue; // p_fish: null → 放行
      out[id] = p.toDouble();
    }
    return out;
  }

  static String describe(Object e) {
    if (e is DioException) {
      final status = e.response?.statusCode;
      final body = e.response?.data;
      final snippet = body == null ? '' : ' ${_snippet(body)}';
      switch (e.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          return '超时$snippet';
        case DioExceptionType.connectionError:
          return '连接失败${snippet.isEmpty ? '（地址不可达或服务未启动）' : snippet}';
        case DioExceptionType.badResponse:
          return 'HTTP $status$snippet';
        default:
          return '${e.type.name}${status == null ? '' : ' HTTP $status'}$snippet';
      }
    }
    return e is FishApiException ? e.message : e.toString();
  }

  static String _snippet(Object? body) {
    final s = body.toString();
    return s.substring(0, math.min(120, s.length));
  }

  static String normalize(String raw) {
    var s = raw.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }
}
