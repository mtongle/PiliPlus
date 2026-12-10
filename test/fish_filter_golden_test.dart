// Dart ↔ Python 一致性回归测试。
//
// 前置：在仓库根目录放 `dist/golden.json`（由 tools/fish_export_model.py 生成，
// 含 100~200 条真实评论的 39 维特征与 Python `booster.predict()` 的 p_fish）。
// 文件不存在时跳过，不影响常规 CI。
//
// 断言：Dart 端 p(fish) 与 Python 端的最大绝对差 < 0.02（实测 8e-16）。
import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/fish_filter/bagu.dart';
import 'package:PiliPlus/fish_filter/features.dart';
import 'package:PiliPlus/fish_filter/fish_comment.dart';
import 'package:PiliPlus/fish_filter/lgb_scorer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final goldenFile = File('dist/golden.json');
  final modelFile = File('assets/fish/fish_lgb.json');
  final wordlistFile = File('assets/fish/bagu_wordlist.json');

  test('Dart 打分与 Python predict 逐条一致（最大绝对差 < 0.02）', () {
    if (!goldenFile.existsSync() ||
        !modelFile.existsSync() ||
        !wordlistFile.existsSync()) {
      // ignore: avoid_print
      print('跳过：缺 dist/golden.json 或模型资产');
      return;
    }

    BaguLexicon.loadFromJsonString(wordlistFile.readAsStringSync());
    final scorer = LgbScorer.fromJsonString(modelFile.readAsStringSync());
    final golden =
        jsonDecode(goldenFile.readAsStringSync()) as Map<String, dynamic>;
    final rows = (golden['rows'] as List).cast<Map<String, dynamic>>();
    final names = (golden['feature_names'] as List).cast<String>();

    expect(
      names.join(','),
      [...FishFeatures.featureNames, 'acc_level'].join(','),
      reason: '特征顺序必须与 Python 一致',
    );

    var maxDiff = 0.0;
    var maxFeatDiff = 0.0;
    for (final row in rows) {
      final comment = FishComment(
        id: 0,
        text: row['text'] as String? ?? '',
        uname: row['uname'] as String? ?? '',
        level: (row['level'] as num?)?.toInt() ?? 0,
        videoTitle: row['video_title'] as String? ?? '',
        parentText: row['parent_text'] as String? ?? '',
        parentUname: row['parent_uname'] as String? ?? '',
      );
      final mine = FishFeatures.vector(comment);
      final py = (row['features'] as List)
          .map((e) => (e as num).toDouble())
          .toList();
      for (var i = 0; i < py.length; i++) {
        final d = (mine[i] - py[i]).abs();
        if (d > maxFeatDiff) maxFeatDiff = d;
      }
      final d = (scorer.predict(mine) - (row['p_python'] as num).toDouble())
          .abs();
      if (d > maxDiff) maxDiff = d;
    }

    // ignore: avoid_print
    print('golden ${rows.length} 条：特征最大差 $maxFeatDiff，'
        '分数最大差 $maxDiff');
    expect(maxFeatDiff, lessThan(1e-9), reason: '38+1 维特征必须逐位一致');
    expect(maxDiff, lessThan(0.02), reason: 'Dart 与 Python 的 p_fish 偏差超阈值');
  });
}
