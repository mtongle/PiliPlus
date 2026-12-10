import 'dart:convert';
import 'dart:typed_data' show Uint8List;

import 'package:PiliPlus/common/widgets/scaffold/simple_scaffold.dart';
import 'package:PiliPlus/common/widgets/view_safe_area.dart';
import 'package:PiliPlus/fish_filter/fish_correction_store.dart';
import 'package:PiliPlus/fish_filter/fish_filter_service.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/storage_utils.dart';
import 'package:PiliPlus/utils/utils.dart';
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
  late bool _debugScore = Pref.fishFilterDebugScore;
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

  Future<void> _exportCorrections() async {
    final jsonl = FishCorrectionStore.toJsonl();
    if (jsonl.isEmpty) {
      SmartDialog.showToast('暂无纠正记录');
      return;
    }
    final ts = DateTime.now()
        .toIso8601String()
        .substring(0, 19)
        .replaceAll(':', '-');
    await StorageUtils.saveBytes2File(
      name: 'fish_corrections_$ts.jsonl',
      bytes: Uint8List.fromList(utf8.encode('$jsonl\n')),
    );
  }

  Future<void> _copyCorrections() async {
    final jsonl = FishCorrectionStore.toJsonl();
    if (jsonl.isEmpty) {
      SmartDialog.showToast('暂无纠正记录');
      return;
    }
    if (jsonl.length > 90000) {
      await Utils.copyText(jsonl.substring(0, 90000), needToast: false);
      SmartDialog.showToast('记录过大，已复制前 90KB，建议用「导出纠正记录」');
    } else {
      await Utils.copyText(jsonl, needToast: false);
      SmartDialog.showToast('已复制 ${jsonl.split('\n').length} 条 JSONL');
    }
  }

  Future<void> _clearCorrections() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空纠正记录？'),
        content: const Text('本地记录的判断纠正会全部删除，且无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await FishCorrectionStore.clear();
      SmartDialog.showToast('已清空');
    }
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
            ValueListenableBuilder<int>(
              valueListenable: FishCorrectionStore.countNotifier,
              builder: (context, count, _) => ListTile(
                title: const Text('清空纠正记录'),
                subtitle: const Text('删除本地全部纠正记录（会二次确认）'),
                enabled: count > 0,
                onTap: count == 0 ? null : _clearCorrections,
              ),
            ),
            const Divider(height: 1),
            SwitchListTile(
              value: _debugScore,
              title: const Text('显示评分（调试）'),
              subtitle: const Text('每条已打分的评论下方显示 p(fish)：≥90% 红 / 50–90% 橙 / <50% 灰'),
              onChanged: (v) async {
                await GStorage.setting.put(
                  SettingBoxKey.fishFilterDebugScore,
                  v,
                );
                setState(() => _debugScore = v);
                // 已渲染的评论行立即显示/隐藏徽章
                FishFilterService.instance.refresh();
              },
            ),
            const Divider(height: 1),
            ValueListenableBuilder<int>(
              valueListenable: FishCorrectionStore.countNotifier,
              builder: (context, count, _) => Column(
                children: [
                  ListTile(
                    title: const Text('判断纠正记录'),
                    subtitle: Text(
                      count == 0
                          ? '还没有记录：在评论区点评论下方的 ⚑ 即可指正'
                          : '共 $count 条（同一评论重复指正以最后一次为准）',
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed:
                                count == 0 ? null : _exportCorrections,
                            icon: const Icon(Icons.ios_share, size: 18),
                            label: const Text('导出纠正记录'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: count == 0 ? null : _copyCorrections,
                            icon: const Icon(Icons.copy_all_outlined, size: 18),
                            label: const Text('复制'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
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
