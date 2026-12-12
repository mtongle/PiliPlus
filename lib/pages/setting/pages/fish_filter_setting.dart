import 'dart:convert';
import 'dart:typed_data' show Uint8List;

import 'package:PiliPlus/common/style.dart';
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

  /// 端点输入框的即时校验 + 空值状态（未配置时页面顶部给提示）。
  late bool _endpointEmpty = Pref.fishFilterEndpoint.trim().isEmpty;
  String? _endpointError;

  @override
  void initState() {
    super.initState();
    _endpointCtrl.addListener(_onEndpointChanged);
    _endpointError = _validateEndpoint(_endpointCtrl.text.trim());
  }

  @override
  void dispose() {
    _endpointCtrl.removeListener(_onEndpointChanged);
    _endpointCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  /// 空 = 合法（未配置由顶部提示处理）；只看形状，不尝试连。
  static String? _validateEndpoint(String raw) {
    if (raw.isEmpty) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return '格式不对：要 http:// 或 https:// 开头的完整地址';
    }
    return null;
  }

  void _onEndpointChanged() {
    final raw = _endpointCtrl.text.trim();
    final err = _validateEndpoint(raw);
    if (raw.isEmpty == _endpointEmpty && err == _endpointError) return;
    setState(() {
      _endpointEmpty = raw.isEmpty;
      _endpointError = err;
    });
  }

  Future<bool> _saveServer({bool toast = true, bool resetStatus = true}) async {
    final endpoint = _endpointCtrl.text.trim();
    final key = _keyCtrl.text.trim();
    if (_validateEndpoint(endpoint) != null) {
      SmartDialog.showToast('服务端点格式不对，未保存');
      return false;
    }
    await GStorage.setting.put(SettingBoxKey.fishFilterEndpoint, endpoint);
    await GStorage.setting.put(SettingBoxKey.fishFilterApiKey, key);
    _service.invalidateClient(resetStatus: resetStatus);
    if (!mounted) return true;
    setState(() => _testResult = null);
    if (toast) SmartDialog.showToast('服务配置已保存');
    return true;
  }

  Future<void> _toggle(bool value) async {
    await GStorage.setting.put(SettingBoxKey.fishFilterEnable, value);
    setState(() => _enable = value);
    SmartDialog.showToast(value ? '已开启，进入评论区自动生效' : '已关闭');
  }

  Future<void> _test() async {
    final endpoint = _endpointCtrl.text.trim();
    if (endpoint.isEmpty) {
      setState(() {
        _testOk = false;
        _testResult = '先填服务端点，再测试连接';
      });
      SmartDialog.showToast('先填服务端点');
      return;
    }
    setState(() {
      _testing = true;
      _testResult = null;
    });
    // 测的是输入框里的当前内容，不是已保存的值
    final r = await _service.testConnection(
      endpoint: endpoint,
      apiKey: _keyCtrl.text.trim(),
    );
    if (r.ok) {
      // 通了就静默落盘，省掉「再去点保存」这一步；保留刚测到的延迟
      await _saveServer(toast: false, resetStatus: false);
    }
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
        content: const Text('本地记录的判断纠正会全部删除，已指正的评论会回到服务端判定，且无法恢复。'),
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
      // 内存里的指正也一起失效
      _service.reloadCorrections();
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
            if (_endpointEmpty)
              ListTile(
                leading: Icon(
                  Icons.error_outline,
                  color: theme.colorScheme.error,
                ),
                title: const Text('先填服务端点并测试连接'),
                subtitle: const Text('留空时不会发出任何请求，评论区全部按原样显示'),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: TextField(
                controller: _endpointCtrl,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: '服务端点',
                  hintText: FishFilterService.sampleEndpoint,
                  helperText: _endpointError != null
                      ? null
                      : '局域网地址，不带 /v1/score',
                  errorText: _endpointError,
                  border: const OutlineInputBorder(),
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
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Row(
                children: [
                  _buildTestButton(),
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
                _testResult ?? '未测试。测的是上面输入框里的地址；空批调 /v1/score，失败再试 /health。',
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
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: AnimatedBuilder(
                animation: _service,
                builder: (context, _) => _buildThresholdSection(theme),
              ),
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
              subtitle: const Text('清空本次运行的评分、折叠与缓存（用户指正会保留）'),
              onTap: () {
                _service.resetStats();
                SmartDialog.showToast('已重置统计，用户指正保留');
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
              subtitle: const Text(
                '每条已打分的评论下方显示 p(fish) 徽章：≥阈值红 / 阈值下 0.15 内橙 / 更低灰',
              ),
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
                          child: FilledButton.tonal(
                            style: FilledButton.styleFrom(
                              shape: const RoundedRectangleBorder(
                                borderRadius: Style.mdRadius,
                              ),
                            ),
                            onPressed:
                                count == 0 ? null : _exportCorrections,
                            child: const Text('导出纠正记录'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton.tonal(
                            style: FilledButton.styleFrom(
                              shape: const RoundedRectangleBorder(
                                borderRadius: Style.mdRadius,
                              ),
                            ),
                            onPressed: count == 0 ? null : _copyCorrections,
                            child: const Text('复制'),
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

  Widget _buildTestButton() {
    final style = FilledButton.styleFrom(
      shape: const RoundedRectangleBorder(borderRadius: Style.mdRadius),
    );
    final icon = _testing
        ? const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.wifi_tethering, size: 18);
    final label = Text(_testing ? '测试中…' : '测试连接');
    final onPressed = _testing ? null : _test;
    // 未配置端点时用实心按钮抢占视线，配置好了回到宿主的 tonal 风格
    return _endpointEmpty
        ? FilledButton.icon(
            style: style,
            onPressed: onPressed,
            icon: icon,
            label: label,
          )
        : FilledButton.tonalIcon(
            style: style,
            onPressed: onPressed,
            icon: icon,
            label: label,
          );
  }

  /// 宿主风格的「文本标签 + 行内滑块」，拖动即时重算整页折叠。
  Widget _buildThresholdSection(ThemeData theme) {
    final scheme = theme.colorScheme;
    final labelStyle = theme.textTheme.bodySmall?.copyWith(
      color: scheme.outline,
    );
    final total = _service.scoreDistribution.fold<int>(0, (a, b) => a + b);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('折叠阈值', style: theme.textTheme.titleMedium),
            const Spacer(),
            Text(
              _threshold.toStringAsFixed(2),
              style: theme.textTheme.titleMedium?.copyWith(
                color: scheme.primary,
              ),
            ),
          ],
        ),
        Row(
          children: [
            Text('0.50', style: labelStyle),
            Expanded(
              child: Slider(
                value: _threshold,
                min: 0.5,
                max: 0.99,
                divisions: 49,
                label: _threshold.toStringAsFixed(2),
                onChanged: (v) {
                  setState(() => _threshold = v);
                  // 拖动过程中就按新阈值重算，评论区返回时已经是新结果
                  _service.applyThreshold(v);
                },
                onChangeEnd: (v) async {
                  await GStorage.setting.put(
                    SettingBoxKey.fishFilterThreshold,
                    v,
                  );
                  _service.applyThreshold(v);
                },
              ),
            ),
            Text('0.99', style: labelStyle),
          ],
        ),
        Text(
          'p(fish) ≥ ${_threshold.toStringAsFixed(2)} 时折叠，越低越激进。'
          '本次已评分 $total 条，其中 ${_service.foldedCount} 条在阈值之上。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.outline,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 10),
        _ScoreHistogram(
          buckets: _service.scoreDistribution,
          threshold: _threshold,
        ),
      ],
    );
  }
}

/// 本次已评分分布（5 档比例条 + 阈值竖线），用来校准阈值。
class _ScoreHistogram extends StatelessWidget {
  const _ScoreHistogram({required this.buckets, required this.threshold});

  final List<int> buckets;
  final double threshold;

  static const _labels = ['<0.5', '0.5', '0.7', '0.85', '≥0.95'];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final total = buckets.fold<int>(0, (a, b) => a + b);
    if (total == 0) {
      return Text(
        '还没有评分数据：开启后进任意视频评论区，回来这里就能看到分布。',
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.outline,
          height: 1.5,
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        const double gap = 2;
        final usable = constraints.maxWidth - gap * (buckets.length - 1);
        final labelStyle = theme.textTheme.labelSmall?.copyWith(
          color: scheme.outline,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 10,
              child: Stack(
                children: [
                  Row(
                    children: [
                      for (var i = 0; i < buckets.length; i++) ...[
                        if (i > 0) const SizedBox(width: gap),
                        SizedBox(
                          width: usable * buckets[i] / total,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(
                                alpha: 0.18 + i * 0.14,
                              ),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  Positioned(
                    left: (constraints.maxWidth * threshold)
                        .clamp(0.0, constraints.maxWidth - 2),
                    top: 0,
                    bottom: 0,
                    child: Container(width: 2, color: scheme.error),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final label in _labels) Text(label, style: labelStyle),
              ],
            ),
          ],
        );
      },
    );
  }
}
