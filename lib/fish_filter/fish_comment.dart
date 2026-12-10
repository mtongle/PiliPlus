/// 一条待打分的评论（纯 Dart DTO，不依赖 protobuf / Flutter）。
///
/// 与 Python 侧 `features.extract(row)` 的输入字段一一对应：
/// text / uname / level / video_title / parent_text / parent_uname。
class FishComment {
  const FishComment({
    required this.id,
    required this.text,
    this.uname = '',
    this.level = 0,
    this.videoTitle = '',
    this.parentText = '',
    this.parentUname = '',
  });

  /// 评论 rpid（仅用于回填分数，不参与特征）。
  final int id;
  final String text;
  final String uname;

  /// B 站等级 0-6（对应 `ReplyInfo.member.level`）。
  final int level;
  final String videoTitle;
  final String parentText;
  final String parentUname;
}
