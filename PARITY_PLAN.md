# Notepad++ 功能补齐计划 (native-macos)

> ✅ 主计划条目已全部完成（2026-06-13）。此后按上游小版本增量补齐。
> 当前构建基准：**v8.9.9.1**，CI `NPP_COMMIT` = `afe1c971f3666b125ebfccf57b19f282e13ef0ac`
> （见 `.github/workflows/release.yml` / `scripts/package-macos.sh`）。
> 2026-12-22 同步 Scintilla 5.7.0 和 Lexilla 5.6.0。Lexilla 构建改用上游要求的
> C++20，合入上游 LexUser 大小写转换及字符判断更新，保留 macOS 的 `_itoa` 适配。
> 本机 arm64 两项依赖构建、`swift build` 和 `swift test --filter 'Lexilla|UDL|Scintilla'`
> （24 项）通过。后续移植及全量测试见下节。
> 2026-11-03 同步上游源码及依赖：Scintilla 5.6.8、Lexilla 5.5.5、Boost 1.92.0。
> 此次同步包含上游函数列表 XML 更新；新增 Windows UI 行为不代表已完成 macOS 功能对齐。
> 2026-11-04 增量同步 Scintilla 5.6.9（XPM 图标颜色回归修复），并移植上游 UDL
> 重新着色的视口保持逻辑；同时保留自动换行子行及水平滚动位置。
> 2026-11-04 验证：Scintilla / Lexilla 通用构建、`swift build`、全量 930 项测试通过；
> 新增 UDL 回归覆盖独立 / 共享视图及自动换行开关，修复前可复现跳动。

基于 2026-06 对 `Sources/` 与上游 `PowerEditor` 菜单/功能集的差距分析。
按"价值 / 工作量"排序,P0 最优先。每项含触改文件与验收标准。
统一验收前提:`swift test && swift build` 通过,新逻辑优先放入
`NotepadMacCore` 并配套单元测试。

---

## 上游增量移植（2026-12-22）

对照上次 CI 固定提交 `eb7ae49b7` 到 `afe1c971f` 的 63 个提交。下表记录本次在 macOS 工作区的改动和验证范围。11 月已移植的功能保留原记录。

| 上游提交 | macOS 行为与回归范围 |
| --- | --- |
| `3fad6159e`、`148c1e17d` | C#、Java、ActionScript、Swift、Go、JavaScript、TypeScript 启用下划线数字分隔符。R 使用 3 组基本关键字和 8 个标识符子样式。按字节读取 Scintilla 样式，检查 R 内置对象颜色及切回 C++ 的单引号分隔符。 |
| `1c7b23e4e` | 导入主题时只接受 1 到 99 的字号。非法覆盖值回退到主题值，样式面板仍限制为 6 到 48。 |
| `ff2530a47`、`4cd56911a` | “窗口”对话框按列排序后，可将整份列表顺序应用到标签。存在固定标签时先确认全部取消固定，取消或列表成员变化时放弃。保留窗口菜单现有的分组排序。文档列表回归覆盖排序、切换、重排和关闭。 |
| `255987b08`、`5b8f339e2`、`59deaaefd` | 会话快照恢复时同名 UDL 优先。删除后重新应用内置语言并保留正文。导入旧版 Delimiters 时补足 6 个字符并转换为 24 个槽位，兼容已有的新版编码。 |
| `75008a8cb`、`f410e936f` | 偏好面板关闭时提交仍在编辑的字段，UDL 修改立即写入。切换界面语言时，从当前文档和排序状态重建窗口菜单。 |
| `b32f629d8`、`d0bf05cbd`、`d8602570e` | 检查中日韩文件名和目录补全。另存为和另存副本在系统确认覆盖前按文件名补扩展名。内联 API 补全按首字符索引候选，覆盖 5000 项无匹配及精确前缀排除。 |
| `907276dab`、`2ccef4531` | 使用 AppKit 中键事件关闭后台标签并恢复焦点。已保存且未固定的标签拖出窗口时通过独立实例打开。修复 `-nosession` 忽略目标文件，按目标屏幕可见范围约束窗口。测试覆盖鼠标事件、参数解析、负坐标屏幕和右侧越界。 |
| NativeLang | 审查 19 份 XML 差异，选择性合并 18 份中的 16 条默认换行文案和 17 条解锁排序提示。意大利语不涉及这两个条目。中英文继续使用内置字符串，验证德语和法语映射。 |

回归文件为 `Tests/NotepadMacTests/EditorHighlightingTests.swift`、`Tests/NotepadMacTests/UpstreamEditorParityTests.swift` 和 `Tests/NotepadMacCoreTests/UpstreamParityTests.swift`。

本机 arm64 修改前全量通过 976 项。新增 15 项，`swift build`、`swift test` 全量通过 **991 项**（308 XCTest、184 项应用 Swift Testing、499 项核心 Swift Testing）。`git diff --check`、中英文 `plutil -lint` 及 18 份 NativeLang XML 新增条目对照上游通过。

验证时发现部分运行虽返回 0，应用测试却缺少结束汇总。串行运行 `swift test --no-parallel` 完整通过。面板测试随后改为直接配置控件，不调用显示窗口和激活应用的流程。默认模式连续两次完整通过，均按三个测试目标的结束汇总核对数量。

验证边界包括以下几点。

- 拖出标签使用合成 AppKit 事件并检查传递的坐标与文件参数。未实际启动第二个进程或连接多台显示器。
- 另存为覆盖文件名委托，未操作系统覆盖确认面板。补全使用功能断言，未测量真实输入延迟。
- 2026-12-22 本地 arm64 构建已从 DMG 提取验证，签名、架构和空白 Rust 文档启动检查通过。未安装。2026-12-23 发布准备沿用上游 `8.9.9.1` 和已测试的 `afe1c971f`。后续上游 `b8038606a` 仅涉及 Windows 安装器。

## 上游近期改动移植（2026-11-30）

本地对照 Notepad++ `d8602570e`，移植与验证基于本机 arm64 的 AppKit 和 Scintilla 调试构建。

| 优先级 | 上游提交 | 实现与回归覆盖 |
| --- | --- | --- |
| 高 | `c3ed07bda` | 按文档切换自动换行，设置中的默认值用于新打开的文档。普通文件和快照在会话中分别保存开启或关闭，快照缺失时从原文件恢复标签设置。回归覆盖旧会话、保存真假值、共享窗口、克隆、独立分屏和大文件限制。 |
| 高 | `289282a6e` | 前后移动、移到首尾和拖动共用固定状态边界。首尾命令移动到当前连续分组的边缘。排序后手动移动会以当前显示顺序为起点，切回手动顺序。回归覆盖组内移动、双向跨界、跨组拖动和组内首尾定位。 |
| 高 | `75738cc98`、`6ed1e3cd6` | 文档列表默认随标签顺序更新，按文档身份跟随新活动行，并在重排或状态更新时保留选择。列表后台更新仅刷新变化的行，行数变化时重新加载。AppKit 回归覆盖同名标签、多选、活动行切换和面板位置。 |
| 中 | `faa972a1c` | 自动识别的 UDL 随 macOS 有效外观重新挑选，优先匹配同外观变体，缺少时回退。手动选择随快照保留。回归覆盖 XML/JSON、旧格式、扩展名及完整文件名匹配、缺少对应变体、Scintilla 实际关键字颜色、选区与视口。 |
| 中 | `f76317145` | 文档列表与 Ctrl+Tab 共用状态图标，优先级依次为监视、文件只读、编辑器只读、已修改、已保存。回归覆盖实际文件锁、编辑器锁、监视切换和两个面板的图标，并验证 Ctrl+Tab 刷新时保留选择。 |

验证结果为 `swift test` 全量 **949 项通过**（308 XCTest、168 项应用 Swift Testing、473 项核心 Swift Testing），其中新增 11 项回归。 `swift build` 与 `git diff --check` 通过。

本机安装验证（2026-11-30）通过。Universal、arm64 和 x86_64 DMG 均从磁盘映像提取应用并通过包校验，Universal 和 arm64 通过本机冒烟测试。首次安装 Universal 版时恢复了 10 个标签和 6 份未保存快照。

随后在 `/Applications` 安装仅含 arm64 的版本并正常启动。本次恢复了 11 个标签，顺序和光标记录一致，7 份未保存快照的 SHA-256 全部匹配。启动时选中了另一标签，验证时通过窗口菜单恢复为替换前的活动标签。x86_64 包完成静态校验。

---

## P0 — 缺失菜单命令(零架构改动,约 1–2 周)✅ 已完成 2026-06-10

实现说明:0.1–0.6 全部落地(0.6 的更新器部分仍按计划留待 P5;
菜单标题保持上游 "Update Notepad++",行为为打开下载页)。
`swift build` 与 `swift test`(412 项)全部通过。

### 0.1 New and Paste
- 实现:`AppDelegate.newDocument` 变体,新建后读剪贴板插入。
- 触改:`AppMenu.swift`、`AppDelegate.swift`。
- 验收:剪贴板有文本时新建标签并粘贴;为空时仅新建。

### 0.2 Proper Case (blend) / Sentence case (blend)
- 实现:在 `TextEditCommands.swift` 的大小写转换中加 blend 语义
  (只改首字母、不强制其余小写)。
- 验收:与上游对同一输入产生相同输出的用例表测试。

### 0.3 Begin/End Select in Column Mode
- 实现:复用现有 Begin Select 锚点,结束时走
  `SCI_SETSELECTIONMODE(SC_SEL_RECTANGLE)` + `SCI_SETRECTANGULARSELECTION*`。
- 触改:`EditorWindowController.swift`、`EditorSurface.swift`。
- 验收:Scintilla 路径生成矩形选区;NSTextView 回退为连续选区。

### 0.4 Cut/Copy/Paste Binary Content
- 实现:自定义 NSPasteboard 类型保存原始字节(含 NUL),粘贴时按
  当前编码注入缓冲区。
- 触改:`EditorWindowController.swift`、`NotepadMacCore` 新增
  `BinaryClipboard.swift`。
- 验收:含 NUL 字节的选区 Copy Binary → Paste Binary 字节级一致。

### 0.5 Function Parameters Next/Previous Hint
- 实现:`CallTipPanelController` 已有 overload 列表,补两个循环切换
  命令与快捷键(默认 Alt+↑/↓ 等价物)。
- 验收:多签名函数可循环显示,单签名时命令禁用。

### 0.6 杂项
- `Validate shortcuts.xml`:复用 `ShortcutsXMLCodec` 做校验并报告错误行。
- `Update Notepad++`:见 P5 更新器;短期保持打开下载页,菜单文案改为
  "Check for Updates…" 避免误导。

---

## P1 — 编码覆盖补全(约 1 周)✅ 已完成 2026-06-10

2026-12-27 [Issue #1 打开性能反馈](https://github.com/RuyimgByCN/Notepad-macOS/issues/1#issuecomment-8080901207)。
在本机 arm64 上，用同一段中文生成 GBK 和 UTF-8 文件，计时范围为
`EditorWindowController(fileURL:...)` 同步初始化，不含应用启动、首帧绘制或造数。
约 4 MiB GBK 文件三次打开中位数由 8.65 秒降至 0.54 秒，同内容 UTF-8 由 0.35 秒变为 0.29 秒。
采样显示旧版在编辑器线程上把全文交给 Foundation 并行尝试多种编码。
普通文件现在跳过 ASCII 前缀，截取至多 8 KiB 进行统计识别，保留全文解码和字节回读校验。
覆盖长 ASCII 头、GB18030 跨采样边界、样本后截断，以及真实编辑器打开 4 MiB 的耗时和内容。
`GBK_OPEN_EXTENDED=1 swift test --filter gbkNovelOpen` 扩展到 10、50 MiB。
独立运行 4、10、50 MiB 分别为 0.56、1.22、5.42 秒。大文件仍有同步转码和编辑器加载成本。
全量复跑 996 项通过（308 + 185 + 503）。首次运行的 UDL 视口测试有两个水平偏移断言失败，
与 GBK 用例一起定向复跑及全量复跑均未重现。未验证后台音频播放。

按[性能规范](docs/performance/README.md)对同一优化工作区另做 1 次预热和 5 次独立测量。
[原始记录](docs/performance/gbk-open-initial.json)的 4、10、50 MiB 打开中位数为 0.774、1.538、6.786 秒。
这组结果比上述单次测量慢，保留两组数据。此前没有相同方法的五轮基线，本次仅建立首次记录。
发布前按相同方法[复测](docs/performance/gbk-open.json)，中位数分别为 0.544、1.195、5.634 秒，三项均通过。
两轮使用相同代码，差异反映运行环境波动。以复测结果作为后续基线。发布前构建及 996 项测试通过。

2026-12-25 [Issue #1](https://github.com/RuyimgByCN/Notepad-macOS/issues/1) 回归修复。
普通文件保留 Unicode 优先级，回退到 CP1252 前复用大文件的字符集识别逻辑。
对识别出的中日韩编码，普通文件还会核对重新编码后的字节是否与原文件一致。
`LegacyEncodingDetectionTests.swift` 覆盖 GBK 保存重开、手动指定编码、
GB18030 四字节字符、Big5、Shift-JIS、EUC-KR、CP1252 和 UTF-8。
本机 `swift test` 全量 993 项通过（308 + 184 + 501）。arm64 安装包通过签名、完整性和启动验证，编码回归在核心层验证。

实现说明:新增 24 种编码(ISO 8859-3/4/5/6/7/8/9/10/13/14、KOI8-U、
TIS-620、Windows-949、OEM 737/775/852/855/857/860/862/863/865/869),
Encoding 菜单改为上游式 "Character sets" 地区分组。顺带修复了 4 处
原有的 CFStringEncoding 映射 bug(isoLatin9 实际是 8859-1、dosCP850
实际是 cp775、dosCP866 是未定义值、windowsCP1255-1258 传入了非法
codepage 号)。例外:OEM 720/858 无 CF 支持、OEM 861 的 macOS CF
解码表损坏(解码走 cp775),三者 defer——如需支持须实现自带字节
映射表并贯通 String.Encoding 之外的自定义编解码管线。每种新编码
均有 round-trip 与字节级回归测试(swift test 416 项全过)。

- 目标:补 ISO 8859-3/4/5/6/7/8/10/13/14、KOI8-U、TIS-620、
  Windows-949、OEM 720/737/775/852/855/857/858/860–869。
- 实现:`TextEncodingOption` 扩展,经 `CFStringEncoding`
  (`kCFStringEncodingISOLatin*`、`kCFStringEncodingDOS*` 等)桥接;
  CF 不支持的少数 OEM 页内置 256 项映射表。
- 触改:`TextFileCodec.swift`、Encoding 菜单构建处。
- 验收:每种新编码的 round-trip 测试(decode→encode 字节一致);
  "Reload as Encoding / Convert to" 菜单分组与上游一致。
- 注:"ANSI" 在 macOS 无系统代码页概念,映射为 Windows-1252 并注明。

---

## P2 — 语法高亮语言覆盖(高价值,约 2–3 周)✅ 已完成 2026-06-10

实现说明:`NotepadPlusLexillaMapping` 重写为与上游
`ScintillaEditView::_langNameInfoArray` 一致的完整 language→lexer 表
(~95 种语言),C 族(java/javascript/typescript/cs/swift/go/
actionscript/rc)按上游惯例共用 cpp lexer,scheme→lisp、nim→nimrod、
fortran77→f77、cobol→COBOL、postscript→ps 等别名逐一核对过本地
Lexilla lexer 目录。折叠属性与关键字槽位走既有通用路径,XML DTD
槽位特例保留。新增上游映射表镜像测试与目录覆盖率(≥90%)测试,
swift test 418 项全过。

现状:`ScintillaLexilla.swift` 仅映射 ~31 种语言,其余 ~60 种回退轻量高亮。
上游大量语言复用同一 Lexilla lexer,多数缺口只是映射缺失:

1. 别名扩容(低成本高收益):
   - `java / javascript / typescript / cs / objc / go / swift / scala /
     verilog…` → `cpp` lexer(同上游 `SCLEX_CPP` 用法),按
     `stylers.model.xml` 风格 ID 着色,关键字集走 `langs.model.xml`。
   - `pascal→pascal`、`haskell→haskell`、`latex→tex`、`matlab→matlab`、
     `vhdl→vhdl`、`lisp→lisp`、`erlang→erlang`、`smalltalk→smalltalk` 等
     直接名补入 `directNames`(liblexilla 默认编译全部 lexer,先用
     `_lm*` 符号脚本核对)。
2. 每语言核对 keyword set 槽位(参考上游 `ScintillaEditView::setXxxLexer`),
   特殊槽位仿照现有 XML 的 `xmlKeywordSetIndex` 模式处理。
3. 折叠属性:对新映射语言开启对应 `fold.*` lexilla properties。
- 验收:每新增语言一个快照测试(样例文件 → 风格 ID 序列),
  目标覆盖上游语言菜单 ≥ 90%。

---

## P3 — 正则引擎对齐(约 2 周,分两步)— 第一步 ✅ 已完成 2026-06-10

实现说明:新增 `BoostRegexTranslation`(NotepadMacCore)。模式翻译:
`\<`/`\>` 词界 → `\b(?=\w)`/`\b(?<=\w)`(字符类内保持字面量);
`\K`、`(?R)`/`(?0)`、`(?&name)`、`(?(...)...)`、`(?>...)`、`\g` 给出明确
不支持错误,Find 面板状态栏显示原因。替换模板翻译:`\1`-`\9`→`$1`-`$9`、
`$&`→`$0`、`${n}`→`$n`、`\n\t\r` 展开、字面 `$` 转义。`replaceNext`
正则路径现在也支持捕获组替换(对齐上游单次替换行为),并修复了
findRegex 漏掉 dotMatchesLineSeparators 的问题。`[[:alpha:]]` 与 `\R`
经测试 ICU 原生兼容,无需翻译。9 个新用例,swift test 427 项全过。
第二步(boost::regex C++ 桥,100% 兼容)仍为可选项。

上游 Boost::regex(PCRE 风格)vs 现有 NSRegularExpression(ICU)。

- 第一步(兼容层):在 `TextSearch.swift` 前置翻译层,处理常见差异
  (`\R`、POSIX 类、`\<` `\>` 词界等 → ICU 等价式),不可译语法给出
  明确错误提示;文档化剩余差异。
- 第二步(可选,完整对齐):新增 SwiftPM C++ target `CBoostRegexBridge`,
  编译上游同款 boost::regex 搜索(参照 `BoostRegexSearch.cxx`),
  Find/Replace 在 Scintilla 路径走该桥,NSTextView 回退 ICU。
- 验收:移植上游正则测试用例集,第一步通过 ≥ 80%,第二步 100%。

---

## P4 — 双视图/分屏(最大单项,约 3–4 周)— 克隆分屏 ✅ 已完成 2026-06-10

实现说明:本项目是"每文档一窗口 + 自绘标签栏"架构(非上游单窗口双
tab 区),因此 P4 落地为窗口内克隆分屏:View > Clone to Other View 在
`NSSplitView` 中创建第二个 Scintilla 表面,经 `SCI_GETDOCPOINTER`/
`SCI_SETDOCPOINTER` 共享同一文档(独立光标/滚动/折叠,编辑实时互通),
再次执行即关闭分屏并 detach 文档引用;View > Focus on Another View
(F8)在两面间切换焦点。克隆面镜像主面的字体/换行/边距/样式配置;
NSTextView 回退路径禁用该菜单(documentPointer 为 nil)。跨文档
"Move to Other View" 由既有 "Move Tab to New Window" + 跨窗口滚动
同步承接,记为架构性差异。swift test 429 项全过;克隆面的手工视觉
验证待打包后进行。

- 目标:Move to Other View、Clone to Other View、Focus on Another View、
  Synchronize Across Views。
- 实现:
  1. `EditorWindowController` 引入 `NSSplitView`,持有两个 tab group +
     两个 `EditorSurface`;第二视图惰性创建,空时折叠。
  2. Clone 复用同一 Scintilla document:`SCI_GETDOCPOINTER` /
     `SCI_SETDOCPOINTER` + 引用计数(`SCI_ADDREFDOCUMENT`),
     两视图实时同文档、各自光标/折叠状态。
  3. 会话持久化扩展 `AppSession.swift`:视图归属、分栏比例、克隆关系。
  4. Synchronize Across Views = 现有滚动同步逻辑限定到同窗口两视图。
- 风险:NSTextView 回退路径不做克隆(降级为只读副本或禁用菜单)。
- 验收:克隆后任一侧编辑另一侧即时可见;关闭一侧不丢文档;
  会话重启恢复双视图布局。

---

## P5 — 生态与周边(约 2 周,可并行)— 主体 ✅ 已完成 2026-06-10

实现说明:
- 插件缓冲区改写协议:新增 `PluginEditScript`(JSON v1,动作
  replaceSelection/insertAtCaret/replaceRange/setText,UTF-16 偏移,
  顺序应用,越界报错)。宿主以 `NOTEPAD_MAC_EDIT_SCRIPT_FILE` 注入
  临时结果文件路径(宿主独占该键,防伪造);命令成功退出后宿主校验
  并应用到活动缓冲区,只读文档拒绝,Plugin Admin 面板回显应用结果。
- Open in New Instance / Move to New Instance:Window 菜单新增,经
  `NSWorkspace` `createsNewApplicationInstance` 启动并传 `-nosession`
  隔离会话;未保存文档先提示保存,Move 成功后关闭本实例标签页。
- 自动更新器 defer:项目尚无发布渠道(无 appcast/GitHub releases),
  Sparkle 集成留待建立分发流程后;Help > Update Notepad++ 维持打开
  下载页行为。swift test 435 项全过。

- 插件:不做 Win32 DLL ABI(维持设计决定);扩展 manifest ABI
  增加"缓冲区改写"协议(JSON over stdio:插件返回编辑指令,宿主
  校验后应用),补 reload/update 边缘情况与从 zip/URL 安装。
- 自动更新:集成 Sparkle(或 GitHub Releases 检查 + DMG 引导),
  替换 P0.6 的临时方案;`Set Updater Proxy` 顺带提供。
- Open in New Instance:用 `NSWorkspace` `-n` 启动新进程实现,
  会话/UserDefaults 加多实例写入保护(文件锁)。

---

## P6 — 收尾(约 1 周)✅ 已完成 2026-06-10

实现说明:实时矩形多光标补全(`applyMultiEditEnabled` 现在同时开启
`SCI_SETADDITIONALSELECTIONTYPING` 与
`SCI_SETMOUSESELECTIONRECTANGULARSWITCH`,Alt 拖拽即实时矩形多光标
打字);P0–P5 全部新增 Localization key 已写入 en/zh-Hans 两份
`Localizable.strings`(中文用 positional 占位符处理语序);README
"Current Native Features" 补入此前遗漏的已实现功能(Find in Files、
Document Map、Run 菜单、Shortcut Mapper 等)和本轮全部新功能,
"Remaining parity areas" 改为指向本计划。历史面板文案的全量迁移仍
是渐进工作,新增代码已全部走 Localization helper。

- 本地化:把面板/视图文案迁入 `Localizable.strings`(README 已列为
  未完成项),en + zh-Hans 全量。
- 实时矩形多光标 UI:在现有面板式块编辑之上,接通 Alt+拖拽 →
  `SCI_SETMULTIPLESELECTION` 实时路径(README 自列项)。
- README 重写"Current Native Features":补入已实现但未列出的
  Find in Files、Document Map、Clipboard History、Run 菜单、
  Shortcut Mapper、Incremental Search、哈希工具等,并链接本计划。

---

## 遗留项收尾(2026-06-11)✅ 已完成

本轮把此前文档化的全部 defer 项逐一落地:

1. **P5 自动更新器**:`UpdateChecker`(NotepadMacCore)走 GitHub
   Releases API(仓库由 Info.plist `NotepadMacUpdateRepository` 或
   UserDefaults `UpdateRepositorySlug` 配置),语义版本比较、draft/
   prerelease 过滤、DMG 资产定位;Help > Update Notepad++ 接通检查
   流程,无渠道/无发布时优雅提示并可打开下载页。新增
   `Set Updater Proxy...`(UpdaterProxyStore,仅用于更新检查的
   HTTP/HTTPS 代理)。
2. **P3 第二步 boost::regex 桥**:新增 SwiftPM C++ target
   `CBoostRegexBridge`,编译上游 vendored Boost.Regex 1.90
   (BOOST_REGEX_STANDALONE,与上游同款编译/搜索/格式化 flags:
   ECMAScript|icase、match_not_dot_newline、format_all)。
   `BoostRegexEngine`(UTF-32 桥 + UTF-16 偏移映射)替换
   TextSearch 的全部正则路径,\K、(?R)/(?&name) 递归、条件组、
   原子组、\g{n}、\u/\l/\U…\E 与 (?1A:B) 条件替换全部可用,
   且对 Scintilla 与 NSTextView 两条后端同时生效。ICU 翻译层保留
   作为文档化对照。
3. **P1 例外编码**:OEM 720/858/861 以内置 256 项字节映射表实现
   (`CustomCodePage`),经合成 String.Encoding 贯通
   TextFileCodec.decode/encode、Reload as Encoding、保存与
   Binary 剪贴板;Character sets 菜单按上游分组补全;
   全字节 round-trip 与参考码点回归测试。
4. **P5 插件收尾**:`installNativePlugin(fromArchive:)` 支持 .zip
   (ditto 解压、容忍单层包裹目录与 __MACOSX、定位最浅 manifest),
   Plugin Admin 新增 "Install from URL..."(URLSession 下载→zip
   安装);安装结果带 previousVersion,更新状态行显示版本迁移;
   命令运行中阻止安装/导入。
5. **P6 本地化批次**:迁移 AppDelegate/AppMenu/ShortcutMapper/
   Workspace/UDL 面板剩余 ~75 处硬编码文案到 Localizable.strings
   (en + zh-Hans),Shortcut Mapper 菜单接线改为不依赖标题查找。
6. **P4 上游式双视图**:View > Move to Other View —— 当前文档经
   SCI_SETDOCPOINTER 停靠进相邻 tab 窗口的第二分屏(共享缓冲、
   独立光标/滚动),原窗口隐藏、tab 点击路由到宿主分屏,再次执行
   移回;宿主/被停靠任一关闭时正确拆解;第二分屏聚焦时 Save 路由
   到被停靠文档的控制器;F8 在两面间切换。
7. **Document Peeker**:标签悬停 0.45s 显示浮动预览(标题 + 前
   24 行、每行 ≤120 字符,等宽 9pt,工具提示材质),离开/点击即隐藏。

`swift build` 与 `swift test`(473 项)全部通过。

## 查找/替换对话框上游化(2026-06-11)✅ 已完成

`FindPanelController` 重写为上游 FindReplaceDlg 式选项卡对话框:
查找/替换/文件中查找/项目中查找/标记 五个选项卡(后两个跳转到既有
专用面板),共享选项区随选项卡复用。新增/对齐:反向查找复选框、
全词/大小写/循环查找左列、选取范围内、查找模式分组框(普通/扩展/
正则表达式 + ". 号匹配换行符"仅正则可用)、透明度分组(失去焦点后/
始终 + 滑杆,实时生效并持久化)、右侧按钮列(查找下一个为默认键、
计数、在当前文件中查找全部、查找所有打开文件 → 结果送 Found
Results 面板、关闭=Esc)、替换页四按钮、标记页(全部标记/清除所有
标记/复制标记文本 + 标记行、每次查找前清除)、底部状态栏与折叠
(˄/˅)按钮、查找/替换历史改为 NSComboBox 下拉。配套核心改动:
`TextSearch.replaceAll` 现在尊重"选取范围内"(searchRange 切片替换
后回拼)、新增 `DocumentMatchLocator`(行/列/行文本定位,驱动
"查找全部"结果列表)、`FindDialogState` 持久化(方向/透明度/标记
选项/折叠态)。离屏渲染快照逐页核对过布局;swift test 483 项全过。

## 智能高亮与查找窗口修复(2026-06-11)✅ 已完成

- 智能高亮(Smart Highlighting)默认开启(对齐上游,持久化到
  `smartHighlightEnabled`),此前默认关闭导致"选中单词后相同文本不
  高亮"。指示器样式由浅黄改为上游式绿色(RGB 0,255,0,roundbox,
  under)。`updateSmartHighlight` 同时支持选区与光标处单词两种取词
  (对齐上游 SmartHighlighter),并加单行/长度/非空白守卫。
- 查找对话框首次打开时"查找目标"组合框塌缩:标签列改固定宽 88、
  字段 leading 由 `>=` 改为 `==` 锚定,宽度确定不再被压缩;补
  `find.button.count` 本地化(此前显示英文 "Count")。新增
  组合框最小宽度回归测试与智能高亮默认值测试。

## 对齐上游 v8.9.6.4：ANSI Escape Sequence 词法分析（2026-06-13）✅ 已完成

上游 v8.9.6.4 唯一的功能性提交是 "Add full ANSI EscapeSequence lexing"
（`IDM_LANG_ESCSEQ`，语言 `escseq`，扩展名 `.ans`）。本项目此前已具备全部
前置依赖（`LexEscSeq.cxx` 随 liblexilla 编译、`langs.model.xml`/
`stylers.model.xml` 含 escseq 条目与 16 项 ANSI COLOR 样式、
LanguageCatalog 显示名、`.ans` 解码偏好），唯独 `ScintillaLexilla.lexerNames`
缺 `"escseq"` 映射，导致回退到原生轻量高亮、LexEscSeq 词法器闲置。补一行
映射后端到端打通（样式走 `EditorSurface.applyStyles` 通用路径，按名字从
`StyleCatalog` 取样式经 SCI 应用）。新增 upstreamMappings 测试断言；
swift test 490 项全过。

注：`errorlist`/`searchresult` 为上游内部视图，保持 intentionally unmapped。

## View 菜单「在浏览器中打开」子菜单化（2026-06-13）✅ 已完成

上游 View 菜单直接列出 `IDM_VIEW_IN_FIREFOX / _CHROME / _EDGE / _IE`
四个具体浏览器命令，本项目此前只有单个「Launch in Browser」走系统默认
浏览器。本轮把该项改为「Launch in Browser ▸」子菜单：

- 新增 `BrowserLauncher`（NotepadMacCore，纯 Foundation）：维护
  Firefox / Chrome / Edge / Safari / Brave / Arc / Opera / Chromium /
  Vivaldi 的候选（显示名 + bundle id，顺序对齐上游 Firefox/Chrome/Edge
  在前），`installedBrowsers(bundleExists:)` 经可注入谓词过滤，便于单测。
- AppMenu 在构建菜单时经 `NSWorkspace.urlForApplication(withBundleIdentifier:)`
  探测已安装浏览器，子菜单首项为「Default Browser」（保留原默认浏览器行为），
  之后逐项列出已安装浏览器，`representedObject` 携带 bundle id。
- `EditorWindowController` 抽出 `previewURLForBrowserLaunch()`（文件 URL 或
  临时 HTML），新增 `launchInSpecificBrowser(_:)` 经
  `NSWorkspace.open(_:withApplicationAt:configuration:)` 在指定浏览器打开。
- IE 在 macOS 不存在，按平台差异省略。

新增 `BrowserLauncherTests`（7 项：候选无重复 bundle id/显示名、覆盖上游
三大浏览器目标、谓词过滤、空/全集、顺序保持）。`swift build` 通过；
`swift test` 中 BrowserLauncherTests 全过，其余唯一失败
`scintillaRawNativeTextChangeNotificationIsIgnored` 为既有环境性失败
（dev 未打包 Scintilla framework），在 clean tree 上同样失败，与本次改动无关。

## 全量对等审计 + Mac Cyrillic 编码补齐（2026-06-13）✅ 已完成

以当时本地 `upstream/notepad-plus-plus/`（**v8.9.6.4**, 历史 pin `6ab5c211`；
现已前移至 v8.9.8.0，见下文）为基准，逐域
核对了 `menuCmdID.h` 的 567 个命令 ID 与本地实现：

- **语言**（95 `IDM_LANG_*`）：`ScintillaLexilla.lexerNames` 覆盖全部命名语言，
  另含 dart/markdown/zig 额外项；`errorlist/searchresult` 按设计故意不映射。✅
- **编辑**（48 `IDM_EDIT_*`）：大小写 6 变体、16 种排序+随机+反序、行操作、
  空白↔制表符双向、注释三式、书签、多选、复制路径/文件名、二进制剪贴板、
  日期时间、双向 RTL/LTR 均在。✅
- **查看/查找/偏好/上下文菜单**：完整（标签栏锁定/压缩、更改历史边距等以
  偏好项形式落地）。✅
- **编码**（`IDM_FORMAT_*`）：发现 **1 个真实缺口**——Mac Cyrillic
  （`IDM_FORMAT_MAC_CYRILLIC`，codepage 10007 / `x-mac-cyrillic`）此前缺失。
  注：ISO 8859-16 上游本身就禁用（`Parameters.cpp` 注释、`EncodingMapper`
  codepage `-1`），本地不提供**正确对齐**了实际可见菜单，不算缺口。

**补齐**：`TextEncodingOption` 新增 `macCyrillic` case，经 `cfEncoding(0x07)`
（`kCFStringEncodingMacCyrillic`，CF 合成 NSStringEncoding `0x80000007`）桥接，
加入 `characterSetMenuSections` 的 Cyrillic 分组；西里尔字母 А→0x80 字节回归。
`TextFileCodecTests`（round-trip + 字节值）、`CoreBehaviorTests`（全量显示名
快照 + init 往返）全过；`swift test` 489/490，唯一失败为既有环境性
`scintillaRawNativeTextChangeNotificationIsIgnored`，与本次改动无关。

## 对齐上游 v8.9.7.0（2026-07-15）✅ 已完成

上游 Notepad++ **8.9.7**（`VERSION_PRODUCT_VALUE` = `8.9.7.0`）相对 8.9.6.4 为
漏洞修复 + 回归修复 + 小功能增强。本项目同步如下。

### 构建 / 版本 pin

| 项 | 值 |
|----|-----|
| `NPP_COMMIT`（`release.yml`） | `a6c46fd4cb0fa115ced3b3bfb1ff53fbdb8989f3`（2026-08-21 前移，含 8.9.7 后 master 的会话加载/UIPI 安全修复；`VERSION_PRODUCT_VALUE` 仍为 `8.9.7.0`） |
| 默认 `MACOS_APP_VERSION`（`package-macos.sh`） | `8.9.7.0` |
| Scintilla | **5.6.6**（本地重建 framework） |
| Lexilla | **5.5.3**（universal dylib；含 LexBaan OOB、HTML/XML CDATA 样式、5.5.2/5.5.3 的 LexProgress/LexCPP/LexHTML/LexRuby 修复） |
| 打包资源 | 自动跟上游 `langs.model.xml`、`APIs/css.xml` / `php.xml` 等 |

发版 tag 须为 **`v8.9.7.0`**（与 `resource.h` 一致，禁止自拟小版本号）。

### 功能对等（本机实现，非 Win32 直译）

| 上游 8.9.7 项 | 本项目落地 | 状态 |
|---------------|------------|------|
| Incremental Search「Count」+「nth of total」 | `IncrementalSearchPanelController` + 匹配缓存；`TextSearch.matchOrdinal` | ✅ |
| Folder as Workspace 展开状态跨会话 | `WorkspaceExpandStateStore` + `WorkspacePanelController` 按 root 持久化 | ✅ |
| Print FormFeed as Page Break | `PrintSettings.printFormFeedPageBreak`、偏好勾选、`PrintDocument`/`PrintTextView` | ✅ |
| ANSI EscapeSequence 词法（changelog 亦列） | 已在 v8.9.6.4 轮完成 `escseq` 映射 | ✅ 既有 |
| CSS/PHP 关键字与自动完成 XML | 打包 `cp`/`ditto` 上游资源即可 | ✅ 随 pin |
| 多数 Win32 安全修复 / 剪贴板监听 / 安装器 / WinGUp 等 | 平台无关或不适用 | ⏭ 不做 |

### 触改要点

- 搜索：`IncrementalSearchPanelController.swift`、`EditorWindowController.swift`、
  `TextSearch.swift`
- 工作区：`WorkspaceExpandStateStore.swift`、`WorkspacePanelController.swift`、
  `AppDelegate.swift`、`WorkspaceDocument.folderWorkspace` 挂 root URL
- 打印：`PrintHeaderFooter.swift`、`PrintDocument.swift`、`PrintTextView.swift`、
  `PreferencesPanelController.swift`
- 测试：`CoreBehaviorTests`（matchOrdinal / FormFeed 分页 / expand store）、
  `PrintHeaderFooterTests`（新字段持久化与旧 JSON 兼容）

### 明确未跟（平台 / 架构差异）

- shortcuts.xml 宏 HMAC、session 路径规范化、WinGUp Zip Slip 等 Windows 安全项
- FaW 符号链接冻死 / 条目消失等 Win32 TreeView 特有 bug 补丁（本机用
  `NSOutlineView` + 文件系统 API，按需另修）
- pugixml 升级、Windows 颜色选择器 16 自定义色、TaskDialog 深色消息框等

## 对齐上游 v8.9.8.0（2026-08-25）✅ 已完成

- CI `NPP_COMMIT` 与本地打包基线统一到
  `40f896e6f6c49a29b6ca3f559696dd786f40152d`，默认版本改为 `8.9.8.0`。
- 排序命令与 Notepad++ / NotepadNext 对齐：有选区时处理选中完整行，
  无选区时处理全文；普通、数字、locale、长度、反转和随机排序共用同一范围规则。
- Folder as Workspace 新增持久化的“显示隐藏文件”开关，以及可选的大小、类型、
  修改日期列；隐藏文件枚举对整个目录树递归生效。
- Select and Find Next/Previous 支持空选区时取光标所在单词，并拒绝多行或
  UTF-8 长度达到 1024 字节的上下文查询。
- 上游 `c268dfee5` 的 `config.xml` 面板命令白名单修复仅适用于 Win32
  `WM_COMMAND` 恢复路径；本项目使用强类型 `AppSession` / `WorkspaceDocument`，
  无对应的动态命令执行入口，因此不移植。
- NotepadNext 的 Qt 像素缩放、通知标志与 Finder 内部重构不直接移植；本项目继续
  使用 AppKit/Swift 自有实现及已同步的 Scintilla 5.6.6、Lexilla 5.5.3。

## 明确不做(Won't do)

- Win32 DLL 插件加载 / Wine 桥接。
- Windows 专属项:注册表/资源管理器集成、tray icon、管理员模式、
  Windows 只读属性位。

## 里程碑顺序建议

P0 → P1 → P2(用户感知最强)→ P3 第一步 → P4 → P5/P6 并行 → P3 第二步(可选)。
