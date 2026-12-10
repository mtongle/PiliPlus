import 'package:PiliPlus/common/widgets/scaffold/simple_scaffold.dart';
import 'package:PiliPlus/common/widgets/view_safe_area.dart';
import 'package:PiliPlus/fish_filter/fish_filter_service.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';

/// 「大肥鱼过滤」设置页：开关 / 阈值 / 本次运行统计 / 模型信息。
class FishFilterSettingPage extends StatefulWidget {
  const FishFilterSettingPage({super.key});

  @override
  State<FishFilterSettingPage> createState() => _FishFilterSettingPageState();
}

class _FishFilterSettingPageState extends State<FishFilterSettingPage> {
  final _service = FishFilterService.instance;
  late bool _enable = Pref.fishFilterEnable;
  late double _threshold = Pref.fishFilterThreshold;

  @override
  void initState() {
    super.initState();
    if (_enable) {
      _service.ensureLoaded().then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  Future<void> _toggle(bool value) async {
    await GStorage.setting.put(SettingBoxKey.fishFilterEnable, value);
    setState(() => _enable = value);
    if (value) {
      await _service.ensureLoaded();
      if (!mounted) return;
      setState(() {});
      if (_service.loadFailed) {
        SmartDialog.showToast('模型加载失败，评论将全部放行');
      } else {
        SmartDialog.showToast('已开启，重新进入评论区生效');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SimpleScaffold(
      appBar: AppBar(title: const Text('大肥鱼过滤')),
      body: ViewSafeArea(
        child: ListView(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewPaddingOf(context).bottom + 100,
          ),
          children: [
            SwitchListTile(
              value: _enable,
              title: const Text('启用大肥鱼过滤'),
              subtitle: const Text('本地离线打分，只折叠不删除；评论不出设备'),
              onChanged: _toggle,
            ),
            const Divider(height: 1),
            ListTile(
              title: const Text('折叠阈值'),
              subtitle: Text(
                'p(fish) ≥ ${_threshold.toStringAsFixed(2)} 时折叠。'
                '越低越激进：0.90 约误伤 3% 真人，0.95 更保守。',
              ),
              trailing: Text(
                _threshold.toStringAsFixed(2),
                style: theme.textTheme.titleMedium,
              ),
            ),
            Slider(
              value: _threshold,
              min: 0.5,
              max: 0.99,
              divisions: 49,
              label: _threshold.toStringAsFixed(2),
              onChanged: (v) => setState(() => _threshold = v),
              onChangeEnd: (v) async {
                await GStorage.setting.put(
                  SettingBoxKey.fishFilterThreshold,
                  v,
                );
                SmartDialog.showToast('阈值已保存：${v.toStringAsFixed(2)}');
              },
            ),
            const Divider(height: 1),
            AnimatedBuilder(
              animation: _service,
              builder: (context, _) => Column(
                children: [
                  ListTile(
                    title: const Text('本次运行统计'),
                    subtitle: Text(
                      '已评分 ${_service.evaluatedCount} 条，'
                      '折叠 ${_service.foldedCount} 条',
                    ),
                  ),
                  ListTile(
                    title: const Text('模型'),
                    subtitle: Text(
                      _service.isLoaded
                          ? '${_service.treeCount} 棵 LightGBM 树 · 39 维'
                              '（tone38 + 账号等级）'
                          : (_service.loadFailed ? '加载失败（已降级为放行）' : '未加载'),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            ListTile(
              title: const Text('重置统计'),
              subtitle: const Text('清空本次运行的评分与折叠计数'),
              onTap: () {
                _service.resetStats();
                SmartDialog.showToast('已重置');
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
              child: Text(
                '说明：模型在本地用 38 维文本特征 + 账号等级打分，'
                '不联网、不加载 embedding。被折叠的评论点「展开」即可查看，'
                '评论总数与分页不受影响。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                  height: 1.6,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
