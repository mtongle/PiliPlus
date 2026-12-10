/// 一条待打分的评论（服务端 `/v1/score` 的入参 DTO）。
///
/// 字段与接口契约一一对应：
/// `{"id","text","video_title","parent_text","parent_uname"}`
/// —— 没有 level / uname（服务端用纯语义模型，不看账号等级，这正是方案 A 的取舍）。
class FishComment {
  const FishComment({
    required this.id,
    required this.text,
    this.videoTitle = '',
    this.parentText = '',
    this.parentUname = '',
  });

  /// 评论 rpid（字符串，服务端原样回传）。
  final String id;
  final String text;
  final String videoTitle;
  final String parentText;
  final String parentUname;

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'video_title': videoTitle,
        'parent_text': parentText,
        'parent_uname': parentUname,
      };
}
