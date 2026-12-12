# 大肥鱼过滤（服务端打分 / 方案 A）

在 PiliPlus 里识别「大肥鱼」类 AI 评论，命中后**折叠**（不删除）成一行
「已按 AI 评分折叠」，点「展开」可看原文。

**客户端不再本地打分**：评论收集后整体 POST 给局域网 `fish-detector` 服务，
拿 `p_fish` 后按阈值折叠。服务端模型（纯语义，不看账号等级）由另一条线维护。

## 为什么从「本地树推理」改成服务端

最初交付的是 tone38 + acc_level 的离线 LightGBM（Dart 遍历 300 棵树）。
用户否决了其中的账号等级特征 —— **「和手动过滤 Lv≤2 没区别」**：等级是模型的
主要 gain 来源，保留它等于把「Lv 低的都折叠」包装成 AI 识别，会误伤真人小号。
去掉等级后 tone38 单独 F1 只有 0.74，得不偿失。

改为服务端后，客户端不再需要 38 维特征与树解释器，`features.dart` / `bagu.dart` /
`lgb_scorer.dart` / `assets/fish/` 全部删除（保留只会变成一份没人维护的平行实现）。

## 接口

```http
POST {endpoint}/v1/score
X-API-Key: <key>
Content-Type: application/json

{"comments":[{"id":"322597457457","text":"...","video_title":"...",
              "parent_text":"","parent_uname":""}]}

200 {"results":[{"id":"322597457457","p_fish":0.93}]}
```

- **端点没有默认值**：首次使用要在设置页填自己的局域网地址（存本机 Hive，老用户已存的不会被覆盖）
- 单批上限 50 条，一页超过就分批
- `p_fish: null` / 缺 id → 该条放行
- 失败（超时/不可达/4xx/5xx/格式错）→ 整批放行，熔断 60s

## 怎么开

设置 → 评论设置 → **大肥鱼过滤**（`/fishFilter`）

| 项 | 默认 | 说明 |
|---|---|---|
| 开关 | 关 | 关掉时 `evaluatePage` 直接 return，零请求 |
| 服务端点 | 空（必填） | 自己填 docker compose 部署的家用服务地址；留空不发任何请求 |
| API Key | 空 | 只存本机 Hive（明文，未加密），不入库、不写日志 |
| 折叠阈值 | **0.90** | 服务端换模型后需重新校准；越低越激进 |
| 测试连接 | — | 空批 POST `/v1/score`，失败再试 `GET /health` |
| 显示评分（调试） | 关 | 每条评论下方显示 `鱼 87%` 徽章（含折叠占位条） |
| 判断纠正记录 | — | 条数统计 + 导出 JSONL / 复制 / 清空 |

## 三个交互（真机反馈后加的）

### 1. 调试评分徽章

「显示评分（调试）」打开后，每条**已被打分**的评论在正文下方显示一枚小徽章：

```
鱼 87%
```

配色**跟着 `Pref.fishFilterThreshold` 走**，不再硬编码 0.90/0.50：
`p ≥ 阈值` 红（`colorScheme.error`）、`阈值 - 0.15 ≤ p < 阈值` 橙（`colorScheme.tertiary`）、
`p` 更低灰（`colorScheme.outline`）。三类都是主题角色色，深色主题下对比度与宿主一致。
折叠占位条同样带分数（`已按 AI 评分折叠` 后面跟同一枚徽章）。
开关关闭时徽章完全不渲染（折叠条上也不显示）。切换开关会立刻刷新已渲染的行
（`FishFilterService.refresh()` → 折叠宿主 `setState`）。

### 2. 判断纠正按钮（指正即生效、可撤销）

过滤开启时，**已打过分**的评论正文下方、徽章右侧有一个小旗按钮：

- 没指正过：`Icons.flag_outlined`（`outline` 色）。点一下**立刻生效**——
  当前折着的评论立即展开（视为真人）、当前放行的立即折叠（视为鱼），
  toast「已指正为鱼，已折叠」/「已指正为真人，已展开」。
- 已指正过：`Icons.flag`（实心，`primary` 色），tooltip「已指正为鱼，再点撤销」。
  再点一下删掉这条记录、回到服务端阈值判定，toast「已撤销指正」。

内存里用 `FishFilterService._overrides`（`true` 强折 / `false` 强放行）覆盖阈值结论，
启动时从 Hive 的纠正记录还原（`judgment` 取反即用户标签）。
从未打分的评论不渲染旗标，也不会写出 `p_fish: null` 的脏记录。
折叠占位条的操作行里也有同一个按钮，不用先展开。

### 3. 纠正记录导出

设置页显示条数，两个按钮：

- **导出纠正记录** → `StorageUtils.saveBytes2File`（PiliPlus 现有的 file_picker 保存机制，
  Android 走系统「保存到」对话框，桌面直接写盘），文件名 `fish_corrections_<时间>.jsonl`
- **复制** → 剪贴板；超过 90KB 只复制前 90KB 并提示改用导出

清空按钮带二次确认。存储键：`SettingBoxKey.fishCorrections`（`setting` Box，
每行一个 JSON 字符串），与服务器无关，不入 git。

JSONL 每行形如：

```json
{"rpid":"322597457457","text":"这条评论……","p_fish":0.93,"judgment":"folded","label":"fish","flipped_label":"human","time":"2026-12-10T18:56:00.123"}
```

## UI 改进（`fish-ui-v0.1`）

按 `UI_AUDIT.md` 的 ★ 清单做的 8 项，全部只动渲染层与设置页：

1. **测试连接测输入框里的地址**：`FishFilterService.testConnection({endpoint, apiKey})`
   支持覆写，设置页传 `_endpointCtrl.text`。测通了静默落盘（`_saveServer(toast: false)`）
   并 `invalidateClient(resetStatus: false)`，刚测到的延迟不会立刻被清掉；测的是临时地址时
   不会给已保存的端点记熔断。
2. **端点没有默认值**：`Pref.fishFilterEndpoint` 默认 `''`。空值时设置页顶部出现
   「先填服务端点并测试连接」（`error` 色图标），测试按钮从 `tonal` 升为实心 `FilledButton`；
   端点输入框做 `Uri` 形状校验（非 http/https 直接红字报错，不落盘）。
3. **阈值拖动实时重算**：`Slider.onChanged` → `FishFilterService.applyThreshold(v)`，
   重算 `_folded` 并只在集合真变化时通知；`onChangeEnd` 才写 Hive。滑块改成宿主的
   行内式（`Row [标签, Expanded(Slider)]`，见 `fullscreen_sc.dart`），拖动时数值标签同步。
4. **评分分布预览**：`FishFilterService.scoreDistribution` 统计 5 档
   （`<0.5 / 0.5–0.7 / 0.7–0.85 / 0.85–0.95 / ≥0.95`），设置页用一条 10px 比例条 +
   阈值位置的 `error` 色竖线画出来，把「越低越激进」变成可量化对照。
5. **徽章配色跟阈值**：见上文「调试评分徽章」。
6. **折叠占位行对齐/长按/防溢出**：`_fishNoPad`（与 `_buildCommon` 同一判定）取代写死的
   `noPad: true`，主列表折叠行恢复 45px 正文缩进与 36px 操作行前置；占位文字套
   `Flexible + ellipsis`，深缩进 + 大字号不再横向溢出；`onLongPress` 接回
   `_showMore`（复制/举报/删除/保存）。
7. **指正即生效 + 撤销**：见上文「判断纠正按钮」。
8. **评论流「本页」汇总行**：`video/reply/view.dart` 在排序行（`SliverFloatingHeaderWidget`）
   下方插一条 `_FishFilterStatusBar`（`AnimatedBuilder`，不进 `Obx`）：
   - 正常：`本页 N 条评论，折叠 M 条` + 右侧「全部展开 / 恢复折叠」
     （`toggleExpandAll` 只影响渲染，不改判定）
   - 熔断/不可达：`大肥鱼服务不可达，本页已放行（Ns 后重试）`（`error` 色），整行 tap → `/fishFilter`
   - 未配置端点：`大肥鱼过滤未配置 · 点此填服务端点` → `/fishFilter`
   - 关闭过滤：整行 `SizedBox.shrink()`（零占位）

顺带：`foldList` / `dialogList` 也把 `videoTitle` 传进 `evaluatePage`（`video_title`
不再恒空），`evaluatePage(trackPage: true)` 只由评论流主列表与折叠列表续页打开，
避免楼中楼子页把汇总数字覆盖掉。

## 代码结构

| 文件 | 作用 |
|---|---|
| `lib/fish_filter/fish_comment.dart` | 入参 DTO（id/text/video_title/parent_text/parent_uname） |
| `lib/fish_filter/fish_api_client.dart` | 纯 Dart HTTP 客户端（dio），可脱离 Flutter 单测 |
| `lib/fish_filter/fish_filter_service.dart` | 状态机：分批、熔断、缓存、折叠集合、统计、连接测试 |
| `lib/fish_filter/fish_correction_store.dart` | 纠正记录模型 + Hive 读写 + JSONL 序列化 |
| `lib/pages/setting/pages/fish_filter_setting.dart` | 设置页（开关/端点/Key/阈值/测试/统计） |

## 接入点

1. `ReplyGrpc.mainList / detailList / foldList / dialogList`：拿到整页 `ReplyInfo`
   之后调 `FishFilterService.instance.evaluatePage(...)`，**void、不 await**，
   评论照常返回，不阻塞首屏。`needRemoveGrpc` 一行未改。
   `videoTitle` 由 `VideoReplyController.fishVideoTitle` 提供（`foldList` /
   `dialogList` 也传了，见 UI 改进一节）。
2. `ReplyItemGrpc.build()`：开关打开时统一包一层 `_FishFoldHost`，它监听 service 的
   `notifyListeners()`；只有「折叠态 / 分数 / 指正 / 全部展开」这个指纹变了才 `setState`，
   一页 50 行不会因为一次通知全体重建。命中项换成折叠占位行。
   `replyLevel == 0`（我的评论 / 收藏面板）不参与折叠。
   主楼 5 个渲染点（`video/reply/view.dart`、`main_reply`、`common_dyn_page`、
   `my_reply`、`save_panel`）都走这个 widget，不用逐处改。
3. `videoTitle` 由 `VideoReplyController` 传给 `mainList`，进 `video_title` 字段。

## 降级行为

| 场景 | 行为 |
|---|---|
| 未开启 / 端点为空 | 不请求，全部放行 |
| 连接超时（2s）/ 读超时（5s） | 本批放行；熔断 60s；设置页显示「服务不可达（Ns 后重试）」 |
| HTTP 401 / 500 / 响应格式错 | 同上，`last_error` 里显示状态码与响应片段 |
| 单条 `p_fish: null` | 该条放行，其余照常 |
| 服务恢复 | 下一次请求成功后自动解除熔断 |

## 协议验证（本机实测）

用 Python 写的严格 stub 服务（`X-API-Key` 校验 + 请求体必须恰好是那 5 个字段，
否则 400）跑 `FishApiClient` 的协议冒烟，9 项全过：

```
PASS  score returns 2 of 3 (null skipped)  ({1001: 0.97, 1002: 0.02})
PASS  fish text scored high
PASS  human text scored low
PASS  latency recorded  (181ms)
PASS  bad key throws  (HTTP 401 {detail: bad api key})
PASS  unreachable throws  (连接失败（地址不可达或服务未启动）)
PASS  probe ok  (连通正常 · 2ms)
PASS  endpoint normalized
PASS  exact 5 fields accepted
ALL PASS
```

stub 侧记录的实际上线报文：

```json
{"path":"/v1/score","key":"testkey",
 "body":{"comments":[{"id":"1001","text":"这条有鱼","video_title":"标题A",
                      "parent_text":"","parent_uname":""}]}}
```

这验证了：请求形状、`X-API-Key` 头、`p_fish: null` 当放行、401/不可达的报错文案、
空批探测、端点尾斜杠归一化。**未验证**：真实服务端的行为、真机 UI。

## 已知限制

1. **没有真机/模拟器验证**：`adb devices` 为空，只验证到编译通过 + APK 打包正确 +
   静态分析干净。UI 折叠与真实服务的联调没跑过。
2. 评论正文会发给配置的局域网服务端 —— 这是方案 A 的固有代价，设置页已写明。
3. 折叠状态只在内存（重启后重新打分；服务端有缓存则很快）。
4. 阈值默认 0.90 是旧模型的经验值，服务端换成纯语义模型后**必须重新校准**。
5. `flutter test` 在本容器跑不起来（`cnativeapi` 的 native-assets hook 需要 GTK3/X11
   开发包，无 root 装不了）；本功能是纯 HTTP 客户端，没有可离线断言的模型逻辑，故未加单测。
6. **徽章/纠正按钮/导出对话框没有真机验证**：只过了编译与静态分析。
   按钮放在正文下方左对齐（徽章右 8px），`IconButton` 压缩到 28×28、`iconSize: 17`，
   视觉上应当不抢行；真机上如果挤到楼中楼缩进，优先调 `_buildMessageWithFishMeta` 的间距。
7. **本次 UI 改动（`fish-ui-v0.1`）同样没有真机验证**：折叠行对齐、汇总行落点、
   分布条、深色主题对比度都只做了静态推演，需要真机（深缩进 + 系统字号 1.3 + 深色）复核。

## 构建环境（这个 fork 不是「原版 Flutter 就能编」）

PiliPlus 依赖一组对 Flutter SDK 的补丁（`lib/scripts/*.patch`），不打补丁会有
100+ 个编译错误（`MediaQuery.shortestSideOf`、`RenderParagraph.textPainter` 等）。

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
