/// Dart ↔ Python 一致性自检：跑 golden.json 里每条评论的 38+1 维特征与 p(fish)。
///
/// 用法（仓库根目录）：
///   dart run tool/fish_golden_check.dart [dist/golden.json]
///
/// 退出码 1 = 有超阈值的偏差（特征 >1e-9 记为不一致，分数 >0.02 记为失败）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:PiliPlus/fish_filter/bagu.dart';
import 'package:PiliPlus/fish_filter/features.dart';
import 'package:PiliPlus/fish_filter/fish_comment.dart';
import 'package:PiliPlus/fish_filter/lgb_scorer.dart';

void main(List<String> args) {
  final goldenPath = args.isNotEmpty ? args.first : 'dist/golden.json';
  final golden = jsonDecode(File(goldenPath).readAsStringSync())
      as Map<String, dynamic>;
  final rows = (golden['rows'] as List).cast<Map<String, dynamic>>();
  final names = (golden['feature_names'] as List).cast<String>();

  BaguLexicon.loadFromJsonString(
    File('assets/fish/bagu_wordlist.json').readAsStringSync(),
  );
  final scorer =
      LgbScorer.fromJsonString(File('assets/fish/fish_lgb.json').readAsStringSync());

  assert(
    names.join(',') == [...FishFeatures.featureNames, 'acc_level'].join(','),
    '特征顺序不一致！',
  );

  var maxFeatDiff = 0.0;
  var badFeatCells = 0;
  var maxScoreDiff = 0.0;
  var badScoreRows = 0;
  final featMismatch = <String, int>{};
  final examples = <String>[];

  for (final row in rows) {
    final c = FishComment(
      id: 0,
      text: row['text'] as String? ?? '',
      uname: row['uname'] as String? ?? '',
      level: (row['level'] as num?)?.toInt() ?? 0,
      videoTitle: row['video_title'] as String? ?? '',
      parentText: row['parent_text'] as String? ?? '',
      parentUname: row['parent_uname'] as String? ?? '',
    );
    final mine = FishFeatures.vector(c);
    final py = (row['features'] as List).map((e) => (e as num).toDouble()).toList();
    for (var i = 0; i < py.length; i++) {
      final d = (mine[i] - py[i]).abs();
      if (d > maxFeatDiff) maxFeatDiff = d;
      if (d > 1e-9) {
        badFeatCells++;
        featMismatch.update(names[i], (v) => v + 1, ifAbsent: () => 1);
        if (examples.length < 12) {
          examples.add('${row['id']} ${names[i]}: dart=${mine[i]} py=${py[i]}');
        }
      }
    }
    final p = scorer.predict(mine);
    final d = (p - (row['p_python'] as num).toDouble()).abs();
    if (d > maxScoreDiff) maxScoreDiff = d;
    if (d > 0.02) badScoreRows++;
  }

  print('样本 ${rows.length} 条');
  print('特征最大绝对差：$maxFeatDiff  不一致格子：$badFeatCells');
  if (featMismatch.isNotEmpty) print('按维度：$featMismatch');
  for (final e in examples) {
    print('  $e');
  }
  print('分数最大绝对差：$maxScoreDiff  超 0.02 的行：$badScoreRows');

  final ok = maxScoreDiff < 0.02;
  print(ok ? 'PASS' : 'FAIL');
  exit(ok ? 0 : 1);
}
