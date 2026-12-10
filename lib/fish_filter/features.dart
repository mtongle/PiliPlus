/// tone38 特征提取 —— `bili/ml/features.py` 的 Dart 移植（text + bagu_text + context）。
///
/// 38 维，顺序与 Python `feature_names_for_groups(("text","bagu_text","context"))`
/// 完全一致；模型输入时再在末尾追加 `acc_level`（= FishComment.level）凑成 39 维。
///
/// 与 Python 的差异（都已验证对最终分数无影响，见 test/fish_filter_golden_test.dart）：
/// 1. `len()` 一律按 Unicode 码点计（`runes.length`），与 Python str 一致；
/// 2. Python `\d` 匹配 Unicode 数字，Dart `\d` 只匹配 ASCII —— 评论里的数字基本都是
///    ASCII，且中文全角数字只在 `_RE_MD_LIST` 里出现，实测无差异；
/// 3. Python `$` 允许匹配结尾换行之前，Dart 只匹配字符串末尾 —— 文本已 strip，无差异；
/// 4. `round(x, n)` 用「四舍六入五成双」近似 Python 的 round-half-even。
library;

import 'dart:math' as math;

import 'package:PiliPlus/fish_filter/bagu.dart';
import 'package:PiliPlus/fish_filter/fish_comment.dart';

final RegExp _reZeroWidth = RegExp(r'[\u200b-\u200f\u2060\ufeff]');
final RegExp _reSpace = RegExp(r'[\u00a0\u3000]');

// 文本
final RegExp _reQuotePair = RegExp(r'「[^」\n]{1,30}」|“[^”\n]{1,30}”', unicode: true);
final RegExp _reQuoteDash = RegExp(r'[」』”"]\s*—{1,2}', unicode: true);
final RegExp _reDash = RegExp('——');
final RegExp _reMdBold = RegExp(r'\*\*[^*\n]+\*\*');
final RegExp _reMdHeading = RegExp(r'^\s{0,3}#{1,3}\s', multiLine: true);
final RegExp _reMdList = RegExp(r'^\s*\d{1,2}[.、)]\s', multiLine: true);
final RegExp _reMdCircled = RegExp('[①②③④⑤]');
final RegExp _reSelfWhale = RegExp(
  r'本(?:鲸|肥鱼|鱼(?!塘|鱼|子|身|来|就|质|周|期|月|年|次|地|人|片|视频|儿|尾))'
  r'|本\s*AI|本酱',
  unicode: true,
);
final RegExp _reAsAiOpen = RegExp(
  r'^\s*(?:@[^\s@:：，,。！!?？]{1,24}\s*)?作为.{0,8}(?:AI|人工智能|大模型|语言模型)',
  caseSensitive: false,
  unicode: true,
);
final RegExp _reAction = RegExp(
  r'[（(][^（()）\n]{0,14}(?:尾巴|吐泡泡|甩甩|甩尾|摇尾|摆尾|点鳍|鳍|摇头晃脑'
  r'|咕噜|拍拍肚子|打滚|翻滚)[^（()）\n]{0,10}[）)]|\*[^*\n]{1,10}摇摇?\*',
  unicode: true,
);
final RegExp _reMention = RegExp(r'@([^\s@:：，,。！!?？]{1,24})', unicode: true);
final RegExp _reDanmaku = RegExp(r'[×x✕]\s?\d{1,3}(?!\d)', unicode: true);
final RegExp _reTs = RegExp(r'(?:^|[^0-9:])\d{1,2}:\d{2}(?![:：0-9])', unicode: true);
final RegExp _reSummary = RegExp(
  r'首先.{2,40}其次|综上所述|总而言之|总的来说|希望对你有(?:所)?帮助',
  unicode: true,
);
final RegExp _rePromo = RegExp(
  r'码住|值得(?:收藏|一看|看|细看|存)|适合(?:新手|入门|小白)|可以(?:看看|直接看)|建议收藏|安利',
  unicode: true,
);
final RegExp _reStamp = RegExp(
  r'这条我认|这个我认|这话我认|这句我认|我记下了|我记得了|我记住了|先记下了'
  r'|签收|这话我收下了|收下了|我认了',
  unicode: true,
);
final RegExp _reRatioEval = RegExp(r'——\s*这?[^。！？\n]{0,10}(?:比|把|才是)', unicode: true);
final RegExp _reMoe = RegExp(r'\(￣[▽^ω]￣\)|喵[！!~～。]?\s*$', unicode: true);
final RegExp _reQuestionEnd = RegExp(r'[?？]\s*$', unicode: true);
final RegExp _reEmojiTag = RegExp(r'\[[^\]]{1,12}\]', unicode: true);
final RegExp _reSlang = RegExp(
  r'哈哈哈{2,}|草+$|6{3,}|绷不住|www+|卧槽|我靠|笑死|笑不活',
  unicode: true,
);
final RegExp _reEmojiUni = RegExp(
  r'[\u{1F000}-\u{1F0FF}\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}]',
  unicode: true,
);
final RegExp _reListMark = RegExp(r'^(?:\d{1,2}[.、)]|[①②③④⑤]|[-*•])\s*');
final RegExp _reFiller = RegExp(
  r'的|の|家|大|小|肥|鱼|鲸|娘|蓝色|蓝|白饭|吃|爱|不|是|之|[\s_\-—·・.\d]',
  unicode: true,
);
final RegExp _reNgramStrip = RegExp(
  r'''\[[^\]]{1,12}\]|[\s，。！？、；：,.!?;:"'“”‘’「」『』（）()《》〈〉…—\-·~～]''',
  unicode: true,
);

const String _particleChars = '啊呀吧呢啦嘛哦哈嗨咯捏呗唉诶哟喔噢嘞嗷';

/// Python `re.splitlines()` 的分行口径。
final RegExp _reLineBreak = RegExp(r'\r\n|[\n\v\f\r\x1c-\x1e\x85\u2028\u2029]');

abstract final class FishFeatures {
  /// 38 维名字，顺序 = Python `feature_names_for_groups(("text","bagu_text","context"))`。
  static const List<String> featureNames = [
    // text（26）
    'text_len', 'quote_pairs', 'quote_dash', 'dash_count', 'md_bold',
    'md_heading', 'md_list', 'md_circled', 'self_whale', 'as_ai_open',
    'action_paren', 'mention_owner', 'danmaku_mult', 'ts_mmss', 'ai_summary',
    'promo', 'stamp', 'ratio_eval', 'structured_list', 'moe_suffix',
    'human_question', 'human_short', 'human_slang', 'emoji_tag_density',
    'particle_count', 'at_count',
    // bagu_text（3）
    'bagu_score', 'bagu_hard', 'bagu_soft',
    // context（9）
    'ctx_parent_len', 'ctx_reply_echo', 'ctx_reply_ratio',
    'ctx_parent_question', 'ctx_answer_shape', 'ctx_parent_fish',
    'ctx_title_len', 'ctx_title_overlap', 'ctx_title_ref',
  ];

  /// 提取 38 维（不含 acc_level）。
  static List<double> extract(FishComment c) {
    final text = _clean(c.text).trim();
    final uname = _clean(c.uname).trim();
    final parent = _clean(c.parentText).trim();
    final parentUname = _clean(c.parentUname).trim();
    final title = _clean(c.videoTitle).trim();

    final textNorm = _normNgram(text);
    final parentNorm = _normNgram(parent);
    final titleNorm = _normNgram(title);
    final textGrams2 = _ngrams(textNorm, 2);
    final titleGrams2 = _ngrams(titleNorm, 2);
    final textGrams3 = _ngrams(textNorm, 3);
    final parentGrams3 = _ngrams(parentNorm, 3);

    final mentions = _reMention.allMatches(text).map((m) => m.group(1)!).toList();
    final mentionOwner =
        mentions.any((m) => _ownerLink(uname, m)) ? 1.0 : 0.0;

    final emojiN =
        _reEmojiTag.allMatches(text).length + _reEmojiUni.allMatches(text).length;
    final emojiDensity = _pyRound(emojiN / math.max(_clen(text), 1) * 100, 1);
    final particleN =
        _particleChars.runes.where((r) => text.contains(String.fromCharCode(r))).length;

    final bagu = baguAnalyze(text);

    final f = <String, double>{
      'text_len': _clen(text).toDouble(),
      'quote_pairs': math.min(20, _reQuotePair.allMatches(text).length).toDouble(),
      'quote_dash': _reQuoteDash.hasMatch(text) ? 1 : 0,
      'dash_count': math.min(20, _reDash.allMatches(text).length).toDouble(),
      'md_bold': _reMdBold.hasMatch(text) ? 1 : 0,
      'md_heading': _reMdHeading.hasMatch(text) ? 1 : 0,
      'md_list': _reMdList.hasMatch(text) ? 1 : 0,
      'md_circled': _reMdCircled.hasMatch(text) ? 1 : 0,
      'self_whale': _reSelfWhale.hasMatch(text) ? 1 : 0,
      'as_ai_open': _reAsAiOpen.hasMatch(text) ? 1 : 0,
      'action_paren': _reAction.hasMatch(text) ? 1 : 0,
      'mention_owner': mentionOwner,
      'danmaku_mult': _reDanmaku.hasMatch(text) ? 1 : 0,
      'ts_mmss': _reTs.hasMatch(text) ? 1 : 0,
      'ai_summary': _reSummary.hasMatch(text) ? 1 : 0,
      'promo': _rePromo.hasMatch(text) ? 1 : 0,
      'stamp': _reStamp.hasMatch(text) ? 1 : 0,
      'ratio_eval': _reRatioEval.hasMatch(text) ? 1 : 0,
      'structured_list': _structuredList(text).toDouble(),
      'moe_suffix': _reMoe.hasMatch(text) ? 1 : 0,
      'human_question': _reQuestionEnd.hasMatch(text) ? 1 : 0,
      'human_short': _lenNoEmoji(text) <= 10 ? 1 : 0,
      'human_slang': _reSlang.hasMatch(text) ? 1 : 0,
      'emoji_tag_density': emojiDensity,
      'particle_count': particleN.toDouble(),
      'at_count': math.min(20, mentions.length).toDouble(),
      'bagu_score': bagu.score.toDouble(),
      'bagu_hard': bagu.hard.toDouble(),
      'bagu_soft': bagu.soft.toDouble(),
      'ctx_parent_len': _clen(parent).toDouble(),
      'ctx_reply_echo': parent.isEmpty
          ? 0.0
          : _pyRound(_jaccard(textGrams3, parentGrams3), 4),
      'ctx_reply_ratio': parent.isEmpty
          ? 0.0
          : _pyRound(math.min(20.0, _clen(text) / math.max(_clen(parent), 1)), 4),
      'ctx_parent_question': _parentQuestion(parent).toDouble(),
      'ctx_answer_shape': _answerShape(text, parent).toDouble(),
      'ctx_parent_fish': parent.isNotEmpty &&
              (parentUname.replaceAll('鱼京', '鲸').contains('鱼') ||
                  parentUname.replaceAll('鱼京', '鲸').contains('鲸'))
          ? 1.0
          : 0.0,
      'ctx_title_len': _clen(title).toDouble(),
      'ctx_title_overlap': _pyRound(_jaccard(textGrams2, titleGrams2), 4),
      'ctx_title_ref': _titleRef(text, title).toDouble(),
    };
    return [for (final n in featureNames) f[n]!];
  }

  /// 38 维 + acc_level = 39 维模型输入。
  static List<double> vector(FishComment c) =>
      [...extract(c), _level(c.level).toDouble()];
}

int _level(int v) => v < 0 ? 0 : (v > 6 ? 6 : v);

String _clean(String? s) {
  if (s == null || s.isEmpty) return '';
  return s.replaceAll(_reZeroWidth, '').replaceAll(_reSpace, ' ');
}

int _clen(String s) => s.runes.length;

/// Python `s[:n]`（按码点切）。
String _prefix(String s, int n) {
  final r = s.runes.toList();
  return r.length <= n ? s : String.fromCharCodes(r.sublist(0, n));
}

/// Python `round()` 的近似（half-to-even），用于 1/4 位小数的密度与重合率。
double _pyRound(double x, int digits) {
  final f = math.pow(10, digits).toDouble();
  final scaled = x * f;
  final base = scaled.floorToDouble();
  final diff = scaled - base;
  double out;
  if (diff > 0.5) {
    out = base + 1;
  } else if (diff < 0.5) {
    out = base;
  } else {
    out = base % 2 == 0 ? base : base + 1;
  }
  return out / f;
}

bool _ownerLink(String uname, String mention) {
  if (uname.isEmpty || mention.isEmpty) return false;
  if (uname == mention) return true;
  final core = uname.replaceAll(_reFiller, '');
  if (core.isEmpty) return false;
  final r = core.runes.toList();
  if (r.length >= 2) {
    for (var i = 0; i + 1 < r.length; i++) {
      if (mention.contains(String.fromCharCodes(r.sublist(i, i + 2)))) {
        return true;
      }
    }
    return false;
  }
  return mention.contains(core);
}

int _structuredList(String text) {
  final lines = text
      .split(_reLineBreak)
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  if (lines.length < 2) return 0;
  final body = lines.where((l) => _clen(l) >= 8).toList();
  if (body.length < 2) return 0;
  if (body.where(_reListMark.hasMatch).length >= 2) return 1;
  final lens = body.map(_clen).toList();
  final mean = lens.reduce((a, b) => a + b) / lens.length;
  if (mean > 0 &&
      (lens.reduce(math.max) - lens.reduce(math.min)) / mean <= 0.35) {
    return 1;
  }
  return 0;
}

int _lenNoEmoji(String text) => _clen(text.replaceAll(_reEmojiTag, '').trim());

String _normNgram(String s) => s.replaceAll(_reNgramStrip, '');

Set<String> _ngrams(String s, int n) {
  final r = s.runes.toList();
  if (r.length < n) return const <String>{};
  return {
    for (var i = 0; i + n <= r.length; i++)
      String.fromCharCodes(r.sublist(i, i + n)),
  };
}

double _jaccard(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0.0;
  final inter = a.where(b.contains).length;
  return inter / (a.length + b.length - inter);
}

int _parentQuestion(String parent) {
  if (parent.isEmpty) return 0;
  final t = parent.trimRight();
  if (t.endsWith('?') || t.endsWith('？')) return 1;
  if (parent.contains('真心问') || parent.contains('请问') || parent.contains('求助')) {
    return 1;
  }
  return 0;
}

int _answerShape(String text, String parent) {
  if (parent.isEmpty || text.isEmpty) return 0;
  final body = text.replaceFirst(
    RegExp(r'^\s*@[^\s@:：，,。！!?？]{1,24}\s*', unicode: true),
    '',
  );
  final head = _prefix(body, 12);
  for (final w in const ['是', '因为', '其实', '就是', '可以']) {
    if (head.contains(w)) return 1;
  }
  final first = body.split(RegExp(r'[。！？!?\n]')).first;
  if (_clen(first) >= 6 && !RegExp(r'[?？]').hasMatch(first)) return 1;
  return 0;
}

int _titleRef(String text, String title) {
  final t = _normNgram(text);
  final ti = _normNgram(title);
  final r = ti.runes.toList();
  if (r.length < 4 || t.isEmpty) return 0;
  for (var i = 0; i + 4 <= r.length; i++) {
    if (t.contains(String.fromCharCodes(r.sublist(i, i + 4)))) return 1;
  }
  return 0;
}
