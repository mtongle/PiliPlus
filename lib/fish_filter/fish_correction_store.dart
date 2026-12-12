/// 判断纠正记录的本地存储（Hive，纯本地，与服务器无关）。
///
/// 每条记录 = 用户对「AI 判断」的一次指正：
/// `{rpid, text, p_fish, judgment, label, flipped_label, time}`
/// - `judgment`: `folded`（系统判为鱼、已折叠）/ `released`（系统判为人、已放行）
/// - `label` / `flipped_label`: 当前标签与纠正后的标签（fish / human）
///
/// 同一个 rpid 重复指正以最后一次为准；跨会话持久化在 `setting` Box 的
/// `fishCorrections` 键里（每行一个 JSON 字符串，方便直接拼 JSONL）。
library;

import 'dart:convert';

import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:flutter/foundation.dart';

class FishCorrection {
  const FishCorrection({
    required this.rpid,
    required this.text,
    required this.folded,
    required this.time,
    this.pFish,
  });

  final String rpid;
  final String text;

  /// 系统当前的判断：true = 判为鱼并折叠，false = 放行。
  final bool folded;

  /// 打分时拿到的 p_fish（可能为空：还没打分或服务端没返回）。
  final double? pFish;

  /// ISO8601 本地时间。
  final String time;

  String get label => folded ? 'fish' : 'human';
  String get flippedLabel => folded ? 'human' : 'fish';

  Map<String, dynamic> toJson() => {
        'rpid': rpid,
        'text': text,
        'p_fish': pFish,
        'judgment': folded ? 'folded' : 'released',
        'label': label,
        'flipped_label': flippedLabel,
        'time': time,
      };

  static FishCorrection fromJson(Map<String, dynamic> m) => FishCorrection(
        rpid: m['rpid']?.toString() ?? '',
        text: m['text']?.toString() ?? '',
        folded: (m['judgment']?.toString() ?? '') == 'folded',
        pFish: (m['p_fish'] as num?)?.toDouble(),
        time: m['time']?.toString() ?? '',
      );
}

abstract final class FishCorrectionStore {
  /// 设置页用它实时显示条数。
  static final ValueNotifier<int> countNotifier =
      ValueNotifier<int>(_load().length);

  static List<String> _raw() {
    final v = GStorage.setting.get(
      SettingBoxKey.fishCorrections,
      defaultValue: const <String>[],
    );
    if (v is List) return v.map((e) => e.toString()).toList();
    return const <String>[];
  }

  static Map<String, FishCorrection> _load() {
    final out = <String, FishCorrection>{};
    for (final s in _raw()) {
      try {
        final m = jsonDecode(s) as Map<String, dynamic>;
        final c = FishCorrection.fromJson(m);
        if (c.rpid.isNotEmpty) out[c.rpid] = c;
      } catch (_) {
        // 坏行直接跳过，不让一条脏数据毁掉整个列表
      }
    }
    return out;
  }

  static int get count => countNotifier.value;

  /// 全量记录（rpid → 记录），服务启动时用来还原用户指正。
  static Map<String, FishCorrection> all() => _load();

  /// 记录一次纠正；同一 rpid 覆盖旧记录。
  static Future<void> record({
    required String rpid,
    required String text,
    required bool folded,
    double? pFish,
  }) async {
    final map = _load();
    map[rpid] = FishCorrection(
      rpid: rpid,
      text: text,
      folded: folded,
      pFish: pFish,
      time: DateTime.now().toIso8601String(),
    );
    await GStorage.setting.put(
      SettingBoxKey.fishCorrections,
      [for (final c in map.values) jsonEncode(c.toJson())],
    );
    countNotifier.value = map.length;
  }

  /// 撤销一条指正；不存在时什么也不做。
  static Future<void> remove(String rpid) async {
    final map = _load();
    if (map.remove(rpid) == null) return;
    if (map.isEmpty) {
      await GStorage.setting.delete(SettingBoxKey.fishCorrections);
    } else {
      await GStorage.setting.put(
        SettingBoxKey.fishCorrections,
        [for (final c in map.values) jsonEncode(c.toJson())],
      );
    }
    countNotifier.value = map.length;
  }

  /// 一行一条 JSON（JSONL），按记录写入顺序输出。
  static String toJsonl() {
    final map = _load();
    if (map.isEmpty) return '';
    return map.values.map((c) => jsonEncode(c.toJson())).join('\n');
  }

  static Future<void> clear() async {
    await GStorage.setting.delete(SettingBoxKey.fishCorrections);
    countNotifier.value = 0;
  }
}
