/// LightGBM 树的纯 Dart 解释器（只支持数值分裂，够 tone38 用）。
///
/// 资产格式（tools/export_model.py 导出）：
/// ```
/// {"n_features":39,"n_trees":300,"feature_names":[...],"init_score":0.0,
///  "trees":[{"f":[int...],"t":[double...],"l":[int...],"r":[int...],"v":[double...]}]}
/// ```
/// `f[i] < 0` 表示叶子；否则 `x[f[i]] <= t[i]` 走左子树 `l[i]`，反之走右子树 `r[i]`。
/// 输出 = sigmoid(init_score + Σ leaf_value)，与 `booster.predict()` 逐位对齐。
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

class LgbScorer {
  LgbScorer._({
    required this.featureNames,
    required this.initScore,
    required List<Int32List> splitFeature,
    required List<Float64List> threshold,
    required List<Int32List> left,
    required List<Int32List> right,
    required List<Float64List> leafValue,
  })  : _f = splitFeature,
        _t = threshold,
        _l = left,
        _r = right,
        _v = leafValue;

  final List<String> featureNames;
  final double initScore;
  final List<Int32List> _f;
  final List<Float64List> _t;
  final List<Int32List> _l;
  final List<Int32List> _r;
  final List<Float64List> _v;

  int get treeCount => _f.length;
  int get featureCount => featureNames.length;

  factory LgbScorer.fromJsonString(String source) =>
      LgbScorer.fromJson(jsonDecode(source) as Map<String, dynamic>);

  factory LgbScorer.fromJson(Map<String, dynamic> j) {
    final trees = (j['trees'] as List).cast<Map<String, dynamic>>();
    final fs = <Int32List>[];
    final ts = <Float64List>[];
    final ls = <Int32List>[];
    final rs = <Int32List>[];
    final vs = <Float64List>[];
    for (final tree in trees) {
      fs.add(Int32List.fromList((tree['f'] as List).cast<int>()));
      ts.add(Float64List.fromList(
          (tree['t'] as List).map((e) => (e as num).toDouble()).toList()));
      ls.add(Int32List.fromList((tree['l'] as List).cast<int>()));
      rs.add(Int32List.fromList((tree['r'] as List).cast<int>()));
      vs.add(Float64List.fromList(
          (tree['v'] as List).map((e) => (e as num).toDouble()).toList()));
    }
    return LgbScorer._(
      featureNames: (j['feature_names'] as List).cast<String>(),
      initScore: (j['init_score'] as num?)?.toDouble() ?? 0.0,
      splitFeature: fs,
      threshold: ts,
      left: ls,
      right: rs,
      leafValue: vs,
    );
  }

  /// 单条打分，返回 p(fish) ∈ (0,1)。
  double predict(List<double> x) {
    assert(x.length == featureNames.length);
    var raw = initScore;
    for (var k = 0; k < _f.length; k++) {
      final f = _f[k];
      final t = _t[k];
      final l = _l[k];
      final r = _r[k];
      var i = 0;
      while (f[i] >= 0) {
        i = x[f[i]] <= t[i] ? l[i] : r[i];
      }
      raw += _v[k][i];
    }
    return 1.0 / (1.0 + math.exp(-raw));
  }

  /// 批量打分。
  List<double> predictAll(Iterable<List<double>> rows) =>
      [for (final r in rows) predict(r)];
}
