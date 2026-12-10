import 'package:PiliPlus/common/widgets/scaffold/simple_scaffold.dart';
import 'package:PiliPlus/common/widgets/view_safe_area.dart';
import 'package:PiliPlus/fish_filter/fish_filter_service.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';

/// 「大肥鱼过滤」设置页：开关 / 服务端点 / API Key / 阈值 / 连接测试 / 统计。
class FishFilterSettingPage extends StatefulWidget {
  const FishFilterSettingPage({super.key});

  @override
  State<FishFilterSettingPage> createState() => _FishFilterSettingPageState();
}

class _FishFilterSettingPageState extends State<FishFilterSettingPage> {
  final _service = FishFilterService.instance;
  late bool _enable = Pref.fishFilterEnable;
  late double _threshold = Pref.fishFilterThreshold;
  late final TextEditingController _endpointCtrl =
      TextEditingController(text: Pref.fishFilterEndpoint);
  late final TextEditingController _keyCtrl =
      TextEditingController(text: Pref.fishFilterApiKey);

  bool _testing = false;
  String? _testResult;
  bool _testOk = false;

  @override
  void dispose() {
    _endpointCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveServer() async {
    final endpoint = _endpointCtrl.text.trim();
    final key = _keyCtrl.text.trim();
    await GStorage.setting.put(SettingBoxKey.fishFilterEndpoint, endpoint);
    await GStorage.setting.put(SettingBoxKey.fishFilterApiKey, key);
    _service.invalidateClient();
    if (!mounted) return;
    setState(() => _testResult = null);
    SmartDialog.showToast('服务配置已保存');
  }

  Future<void> _toggle(bool value) async {
    await GStorage.setting.put(SettingBoxKey.fishFilterEnable, value);
    setState(() => _enable = value);
    SmartDialog.showToast(value ? '已开启，进入评论区自动生效' : '已关闭');
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final r = await _service.testConnection();
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testOk = r.ok;
      _testResult = r.message;
    });
    SmartDialog.showToast(r.message);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SimpleScaffold(
      appBar: AppBar(
        title: const Text('大肥鱼过滤'),
        actions: [
          TextButton(onPressed: _saveServer, child: const Text('保存')),
          const SizedBox(width: 8),
        ],
      ),
      body: ViewSafeArea(
        child: ListView(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewPaddingOf(context).bottom + 100,
          ),
          children: [
            SwitchListTile(
              value: _enable,
              title: const Text('启用大肥鱼过滤'),
              subtitle: const Text('服务端打分，只折叠不删除；不可达时全部放行'),
              onChanged: _toggle,
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: TextField(
                controller: _endpointCtrl,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '服务端点',
                  hintText: FishFilterService.defaultEndpoint,
                  helperText: '局域网地址，不带 /v1/score',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _saveServer(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: TextField(
                controller: _keyCtrl,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'API Key',
                  hintText: 'X-API-Key，仅存本机',
                  helperText: '只保存在本机 Hive 设置里，不会同步、不入库',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _saveServer(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _testing ? null : _test,
                      icon: _testing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.wifi_tethering, size: 18),
                      label: Text(_testing ? '测试中…' : '测试连接'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: AnimatedBuilder(
                      animation: _service,
                      builder: (context, _) => Text(
                        _service.statusText,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: (_service.reachable ?? true)
                              ? theme.colorScheme.outline
                              : theme.colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                _testResult ?? '未测试。空批调 /v1/score 验证连通性，失败再试 /health。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _testResult == null
                      ? theme.colorScheme.outline
                      : (_testOk
                          ? theme.colorScheme.primary
                          : theme.colorScheme.error),
                  height: 1.5,
                ),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              title: const Text('折叠阈值'),
              subtitle: Text(
                'p(fish) ≥ ${_threshold.toStringAsFixed(2)} 时折叠。'
                '服务端换模型后请重新校准；越低越激进。',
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
                      '折叠 ${_service.foldedCount} 条，'
                      '请求 ${_service.requestCount} 次',
                    ),
                  ),
                  if (_service.lastError case final err?)
                    ListTile(
                      title: const Text('最后一次错误'),
                      subtitle: Text(
                        err,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            ListTile(
              title: const Text('重置统计'),
              subtitle: const Text('清空本次运行的评分、折叠与缓存'),
              onTap: () {
                _service.resetStats();
                SmartDialog.showToast('已重置');
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
              child: Text(
                '说明：每页评论（含楼中楼）在本地收集后一次性发给服务端打分，'
                '结果回来再折叠，不阻塞评论加载。服务不可达/超时会静默放行并熔断 60 秒。'
                '被折叠的评论点「展开」即可查看，评论总数与分页不受影响。'
                '评论正文会被发送到上面配置的局域网服务端。',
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
