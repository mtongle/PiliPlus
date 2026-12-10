# 大肥鱼过滤（离线版 / 方案 B'）

在 PiliPlus 里离线识别「大肥鱼」类 AI 评论，命中后**折叠**（不删除）成一行
「已按 AI 评分折叠」，点「展开」可看原文。

- 模型：LightGBM 300 棵树，**39 维**输入 = `tone38`（文本表面 + bagu 词表 + 上下文）
  + `acc_level`（B 站等级）
- 推理：纯 Dart 遍历树，无 ONNX、无 embedding、不联网；单条 < 1ms
- 资产：`assets/fish/fish_lgb.json`（577KB）+ `assets/fish/bagu_wordlist.json`（8.7KB）
- 5 折 CV：**P 0.8682 / R 0.8761 / F1 0.8722**（@0.95: P 0.9459 / R 0.7322，人类误伤 23/1313）

## 怎么开

设置 → 评论设置 → **大肥鱼过滤**（`/fishFilter`）

| 项 | 默认 | 说明 |
|---|---|---|
| 开关 | 关 | 关掉时零开销（连模型都不加载） |
| 折叠阈值 | **0.95** | `p(fish) ≥ 阈值` 才折叠；0.90 时人类误伤约 2.9%，0.95 更保守 |

## 代码结构

| 文件 | 作用 |
|---|---|
| `lib/fish_filter/features.dart` | 38 维特征，`bili/ml/features.py` 的逐条移植 |
| `lib/fish_filter/bagu.dart` | 八股词表打分，`feiyu-labor/bagu.py` 的移植（只读文本部分） |
| `lib/fish_filter/lgb_scorer.dart` | LightGBM 树的纯 Dart 解释器 |
| `lib/fish_filter/fish_filter_service.dart` | 单例：资产加载、整页批量打分、折叠集合、统计 |
| `lib/fish_filter/fish_comment.dart` | 输入 DTO（text/uname/level/title/parent） |
| `lib/pages/setting/pages/fish_filter_setting.dart` | 设置页 |
| `tool/fish_export_model.py` | 重训 + 导出资产 + 生成 golden（Python 侧） |
| `tool/fish_golden_check.dart` | Dart↔Python 一致性自检（可单独 `dart run`） |
| `test/fish_filter_golden_test.dart` | 同一检查的测试版（无 golden 时跳过） |

## 接入点

1. `ReplyGrpc.mainList / detailList / foldList / dialogList`：拿到整页 `ReplyInfo`
   之后、返回 controller 之前，`await FishFilterService.instance.evaluatePage(...)`
   一次性把整页（含楼中楼）打分并标记。**`needRemoveGrpc` 一行未改**，上游 rebase 不冲突。
2. `ReplyItemGrpc.build()`：`reason != null`（已删除父评）优先，其次
   `FishFilterService.isFolded(replyItem)` → 渲染折叠占位行。主楼 5 个渲染点
   （`video/reply/view.dart`、`main_reply`、`common_dyn_page`、`my_reply`、`save_panel`）
   都走这个 widget，所以不用逐处改。
3. `videoTitle` 由 `VideoReplyController` 传给 `mainList`，用于 `ctx_title_*` 三维。

## 重训 / 换模型

```bash
export FISH_BASE=/path/to/piliplus-feasibility FISH_ML_DIR=/path/to/bili/ml
/path/to/bili/ml/.venv/bin/python tool/fish_export_model.py
# 产物 dist/fish_lgb.json + dist/bagu_wordlist.json + dist/golden*.json
cp dist/fish_lgb.json dist/bagu_wordlist.json assets/fish/
cp dist/golden.json .          # golden 不入库（含真实评论），仅本地验用
dart run tool/fish_golden_check.dart dist/golden.json
```

`tool/fish_export_model.py` 的口径与 `analysis/ab_eval.py` 完全一致：
`StratifiedKFold(5, shuffle, random_state=42)` + `n_estimators=300, lr=0.05,
num_leaves=31, class_weight='balanced', deterministic=True`，**不做标准化**
（树阈值就是原始特征空间，Dart 端无需 mean/std）。

## 一致性验证（本机实测）

| 检查 | 结果 |
|---|---|
| 1862 条语料 × 39 维特征，Dart vs Python | **最大绝对差 0.0（0 个格子不一致）** |
| 1862 条 p(fish)，Dart 树遍历 vs `booster.predict` | **最大绝对差 8.9e-16** |
| 200 条抽样（`dist/golden.json`） | 同上，0.0 / 8.9e-16 |

速度（x86 桌面 JIT，`tool/fish_golden_check.dart` 同款路径）：模型加载 77ms，
全流程 **0.297 ms/条**，一页 20 条约 **6ms**。

移植时踩过的一个真坑：Python `_RE_NGRAM_STRIP` 里同时有 `"` 和 `'`，Dart 第一版
漏了 ASCII 单引号，导致标题含 `DEMON'S SHOT` 的 3 条样本 `ctx_title_overlap`
漂移 0.002（分数差 0.0056）。补上后归零。

## 已知限制

1. `ctx_parent_fish` 的 `hint.verdict`（规则引擎先验）客户端没有，只按父评昵称判断
   —— 与 Python 侧**未调用 `attach_parent_verdict()` 时完全一致**（训练/评估本来就没用它）。
2. `bagu_score` 依赖的 `analyze()` 全量移植了；`score_fish()` / `analyze_batch()`
   没移植（前者吃昵称签名、tone 模式不用；后者要整批语料）。
3. 折叠状态只存内存，重启 App 后重新打分（无副作用，只是重新算一遍）。
4. 主楼折叠后，楼中楼一起隐藏；展开即恢复原样。
5. 精度天花板是 0.86（没有 768 维 embedding），比线上 807 维模型低 2.04pp。

## 构建环境（这个 fork 不是「原版 Flutter 就能编」）

PiliPlus 依赖一组对 Flutter SDK 的补丁（`lib/scripts/*.patch`），不打补丁会有
100+ 个编译错误（`MediaQuery.shortestSideOf`、`RenderParagraph.textPainter` …）。
本机做法：

```bash
# 1) Flutter 3.47.9（pubspec 精确约束）
curl -L -o flutter.tar.xz https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.47.9-stable.tar.xz
tar -xf flutter.tar.xz -C /opt/data/tools

# 2) 给 SDK 打补丁（顺序同 lib/scripts/patch.ps1 的 android 分支）
cd /opt/data/tools/flutter
for f in modal_barrier text_selection mouse_cursor image_anim layout_builder \
         navigation_drawer popup_menu fab null_safety_for_selectable_region \
         selectable_region editable_text text_field scroll_position scrollable \
         scrollable_gesture draggable_scrollable_sheet scaffold text text_painter \
         sliver refresh_indicator double_tap_gesture media_query \
         bottom_sheet_android scroll_view navigator; do
  git apply --3way "$REPO/lib/scripts/$f.patch"
done

# 3) 给 material_ui 打补丁（pub 缓存里的包，不是 git 仓库 → 直接 git apply）
cd ~/.pub-cache/hosted/pub.dev/material_ui-1.11.0
for f in modal_barrier_material navigation_drawer popup_menu fab text_field \
         scaffold refresh_indicator tabs bottom_sheet_android; do
  git apply "$REPO/lib/scripts/material/$f.patch"
done

# 4) Android SDK：compileSdk 37 在 sdkmanager 里叫 platforms;android-37.0，
#    但 AGP 9.1 按 'android-37' 找目录，必须做软链
sdkmanager "platforms;android-37.0" "build-tools;37.0.0"
ln -sfn $ANDROID_HOME/platforms/android-37.0 $ANDROID_HOME/platforms/android-37

# 5) 构建
flutter config --android-sdk $ANDROID_HOME
flutter build apk --debug
```

首次构建会下 Gradle 9.5.0 + NDK r28c + AGP 9.1，约 7-10 分钟。
