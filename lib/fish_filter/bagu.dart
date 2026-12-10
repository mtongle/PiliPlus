/// 「鱼八股」词表打分器 —— `feiyu-labor/bagu.py` 的 Dart 移植（只读文本部分）。
///
/// 与 Python 版逐条对齐：词表 substring 命中 + TEMPLATES 正则 + EXTRA 字面/正则
/// + 单字硬切 + 议论腔 + 三连排比 + 标点堆叠 + 括号演动作；命中按 (tier, text)
/// 去重后计 hard/soft/shape 三档，按 40/8/12 的权重封顶累加。
///
/// 未移植：`score_fish()`（吃昵称/签名，tone 模式不需要）、`analyze_batch()`
/// （同批同构，需要整批语料，客户端不用）。
library;

import 'dart:convert';
import 'dart:math' as math;

class BaguEntry {
  const BaguEntry(this.tier, this.cls, this.text);

  final String tier;
  final String cls;
  final String text;
}

class BaguResult {
  const BaguResult(this.score, this.hard, this.soft, this.shape);

  final int score;
  final int hard;
  final int soft;
  final int shape;
}

/// 词表（assets/fish/bagu_wordlist.json，来自 dsh-yubagu，MIT）。
abstract final class BaguLexicon {
  static List<BaguEntry> entries = const [];

  static bool get isLoaded => entries.isNotEmpty;

  static void loadFromJsonString(String source) {
    final obj = jsonDecode(source) as Map<String, dynamic>;
    final list = (obj['entries'] as List?) ?? const [];
    entries = [
      for (final e in list)
        if (e is Map && (e['text'] as String?)?.isNotEmpty == true)
          BaguEntry(
            (e['tier'] as String?) ?? 'soft',
            (e['cls'] as String?) ?? '',
            e['text'] as String,
          ),
    ];
  }
}

class _Hit {
  const _Hit(this.tier, this.cls, this.text);

  final String tier;
  final String cls;
  final String text;
}

class _Template {
  const _Template(this.tier, this.cls, this.source);

  final String tier;
  final String cls;
  final String source;
}

const List<_Template> _templates = [
  _Template('hard', '评价腔·破折号', r'[「『"][^」』"]{1,14}[」』"]\s*——'),
  _Template('hard', '评价腔·打分', r'——\s*这?[^。！？\n]{0,10}(我给|我给过|这词|这谐音)'),
  _Template(
    'hard',
    '评价腔·比值',
    r'(谐音|这梗|这词|这评价|这说法|这三个字)[^。！？\n]{0,12}'
        r'比[^。！？\n]{1,10}(都|还)(直白|实在|准|好笑|狠|难|快)',
  ),
  _Template('soft', '评价腔·给我', r'(谐音|梗|词|评价|说法)[^。！？\n]{0,8}(我给|我给过|我接)'),
];

/// 社区清单里高频、但 dsh-yubagu 词表没逐字收录的几条。
const List<_Template> _extra = [
  _Template('hard', '认领', '这条我认'),
  _Template('hard', '认领', '这个我认'),
  _Template('hard', '认领', '这话我认'),
  _Template('hard', '认领', '这句我认'),
  _Template('hard', '比较', r'比[^，。；！？]{0,8}(都)?(稳|重|轻|强|沉|直|平)'),
  _Template('hard', '降维断言', r'不是[^。！？]{1,24}而是'),
  _Template('soft', '降维断言', '说白了'),
  _Template('soft', '降维断言', '本质上'),
  _Template('soft', '降维断言', '说到底'),
  _Template('soft', '降维断言', '先说结论'),
  _Template('soft', '降维断言', '先说一句'),
  _Template('soft', '打分', '接得漂亮'),
  _Template('soft', '打分', '接住了'),
  _Template('soft', '在场', '我守着'),
];

final RegExp _reDivide = RegExp(
  r'(^|[\s，。；:：])([一二三四五六七八九十][、．.]|[①-⑩]|第[一二三四五]，|[1-9][、.)）]\s)',
  unicode: true,
);
const List<String> _summaryWords = [
  '总结一下', '总结如下', '总结三点', '说的其实是', '讲的其实是',
  '本质上', '说到底', '说白了', '先说结论', '先说一句',
];
const List<String> _riseWords = [
  '期待下一期', '期待下期', '继续努力', '会继续', '学到了', '学习到了',
  '受益匪浅', '收获很多', '很有帮助', '条理清晰',
];
final RegExp _reMove = RegExp(
  r'[（(][^）)]{0,12}(甩尾|摇尾|吐泡|摆尾|点鳍|转圈)[^）)]{0,6}[）)]',
  unicode: true,
);
final RegExp _reTriple = RegExp(
  r'([^\s，。、；：]{1,6})[、，,]\s*\1[、，,]\s*\1',
  unicode: true,
);
final RegExp _reBareStrip = RegExp(r'[。．.!！~～\s]', unicode: true);
const Set<String> _shortOk = {'好', '行', '行吧', '嗯', '可以', '收到', 'ok', '好的', '是的'};

const String _regexMeta = r'\[]()^$*+?|';

/// 正则在进程内只编译一次（每条评论要跑 18 条模板/特例）。
final Map<String, RegExp> _reCache = {};

RegExp _re(String pattern) =>
    _reCache[pattern] ??= RegExp(pattern, unicode: true);

/// 与 Python `bagu.analyze(message)` 等价（replies_text 恒为空）。
BaguResult baguAnalyze(String message) {
  final msg = message.trim();
  final seen = <String>{};
  final hits = <_Hit>[];

  void add(String tier, String cls, String text) {
    if (seen.add('$tier\u0000$text')) {
      hits.add(_Hit(tier, cls, text));
    }
  }

  for (final e in BaguLexicon.entries) {
    if (e.text.isNotEmpty && msg.contains(e.text)) {
      add(e.tier, e.cls, e.text);
    }
  }

  for (final t in _templates) {
    final m = _re(t.source).firstMatch(msg);
    if (m != null) {
      add(t.tier, t.cls, _cut(m.group(0)!, 28));
    }
  }

  for (final t in _extra) {
    final pat = t.source;
    if (msg.contains(pat)) {
      add(t.tier, t.cls, pat);
    } else if (pat.split('').any(_regexMeta.contains)) {
      final m = _re(pat).firstMatch(msg);
      if (m != null) {
        add(t.tier, t.cls, m.group(0)!);
      }
    }
  }

  // 单字硬切：去掉句读后整条只剩「行」「好」这类
  final bare = msg.replaceAll(_reBareStrip, '');
  if (_shortOk.contains(bare)) {
    add('hard', '单字硬切', msg);
  }

  // 议论腔：分点 → 总结 / 拔高
  final marks = _reDivide.allMatches(msg).length;
  if (marks >= 2 && _summaryWords.any(msg.contains)) {
    add('shape', '议论腔（分点+总结）', '分点×$marks');
  } else if (marks >= 2 && _riseWords.any(msg.contains)) {
    add('shape', '议论腔（分点+拔高）', '分点×$marks');
  }

  if (_reTriple.hasMatch(msg)) {
    add('shape', '三连排比', '…、…、…');
  }
  if (msg.contains('——')) {
    add('soft', '破折号补充', '——');
  }
  if (_count(msg, '：') > 0 &&
      (_count(msg, '“') + _count(msg, '「')) >= 1 &&
      msg.contains('——')) {
    add('soft', '冒号引号破折号齐上', '标点堆叠');
  }
  final move = _reMove.firstMatch(msg);
  if (move != null) {
    add('soft', '括号演动作', move.group(0)!);
  }

  var hard = 0, soft = 0, shape = 0;
  for (final h in hits) {
    switch (h.tier) {
      case 'hard':
        hard++;
      case 'soft':
        soft++;
      default:
        shape++;
    }
  }
  var score = 0;
  if (hard > 0) score += 40 + 25 * (hard - 1);
  score += math.min(24, 8 * soft);
  score += math.min(36, 12 * shape);
  return BaguResult(math.max(0, math.min(100, score)), hard, soft, shape);
}

int _count(String s, String ch) {
  var n = 0;
  for (var i = 0; i < s.length; i++) {
    if (s.codeUnitAt(i) == ch.codeUnitAt(0)) n++;
  }
  return n;
}

/// Python `s[:n]`（按码点切）。
String _cut(String s, int n) {
  final r = s.runes.toList();
  return r.length <= n ? s : String.fromCharCodes(r.sublist(0, n));
}
