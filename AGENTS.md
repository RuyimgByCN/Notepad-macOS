# NotepadMac 项目开发指南

Notepad++ 的原生 macOS 移植版。Swift 6.0 / AppKit,通过 C/C++ 桥接调用
Lexilla(语法高亮)与 Boost regex,并复用上游 Notepad++ 的部分源码。

开发、审查和交付时遵循[项目规范](docs/PROJECT_STANDARDS.md)，按影响范围执行检查。
性能指标和测量方法见[性能规范](docs/performance/README.md)。

## 不可违反的规则

### 1. 版本号必须跟随上游

- 标签去掉前缀 `v` 后必须与 `upstream/notepad-plus-plus/PowerEditor/src/resource.h` 中的
  `VERSION_PRODUCT_VALUE` 完全一致，保留上游实际段数，禁止自行增减版本号。
- [发布工作流](.github/workflows/release.yml) 的 `Extract version from release tag` 只读取标签。
  发版前核对上游 HEAD 与 `NPP_COMMIT`，使用 `/release-version` 校验。
  命令行可执行 `bash .agents/skills/release-version/check-version.sh "$tag"`。

### 2. `upstream/` 目录的处理

- `upstream/notepad-plus-plus/` **被 `.gitignore` 忽略**,CI 时按 `release.yml`
  内硬编码的 pinned commit(`NPP_COMMIT`)重新 clone。
- 将 `upstream/notepad-plus-plus/` 视为只读依赖。本项目的适配放在受 Git
  跟踪的 `Sources/` 或 `patches/` 下。
- Lexilla 和 Scintilla 的构建脚本从上游当前提交提取源码到 `.build/`，
  并在构建副本上应用 `patches/lexilla/` 和 `patches/scintilla/` 中的适配。
- 本地保留 `upstream/` 副本仅供开发与构建参考,不要提交其内容。
- `upstream/notepad--/`、`upstream/NotepadNext/` 是另外两个上游参考,仅占位/参考用。

### 3. 构建顺序(不可打乱)

```bash
scripts/build-scintilla-framework.sh   # 1. Scintilla 框架
scripts/build-lexilla-dylib.sh         # 2. Lexilla 库，发布时检查两种架构
scripts/package-macos.sh               # 3. 打包 .app + DMG
```

修改打包脚本、签名或发布配置后，必须验证实际 DMG。支持 `packaging-verifier` 的工具应调用它，其他工具直接执行下列检查。
检查可执行位、命名、版本、签名和架构，按[项目规范第 6 节](docs/PROJECT_STANDARDS.md)运行包验证及启动测试。

### 4. 发版流程

- 经授权推送与上游一致的版本标签 → 触发 `release.yml` → 自动构建 DMG + 生成 SHA-256 + 创建 GitHub Release。
- release notes 由 `git log` 自动生成,**请遵循 Conventional Commits**(如 `fix:`, `feat:`,
  `docs:`),以免发版说明杂乱。

### 5. 新功能和每次提交都要留下性能记录，禁止性能退化

- 遵循 [性能规范](docs/performance/README.md)。开发前确定受影响的场景、指标和上次通过的基线。
- 新功能同步增加可复现的性能测试和首份基线，验证对已有路径的影响。每次提交都要留下对比记录；无运行时影响也要说明理由。
- 同条件逐项比较，耗时、内存和 CPU 用量不得增加，吞吐量不得降低。缺少证据、结果不可比或任一指标退化时，不得提交、合并或发布。
- 涉及打开文件、编码或编辑器初始化时，运行 `python3 scripts/check-gbk-performance.py`。不得放宽阈值或用较慢结果覆盖基线。

### 6. 交付前检查

- 修复缺陷先复现并补回归测试。对齐上游时记录源码依据和行为验证，更新 [PARITY_PLAN.md](PARITY_PLAN.md)。
- 保护文件原始编码、未保存内容和会话。测试使用隔离数据，安装前备份，遇到未保存提示由用户决定。
- 运行时变更核对构建及三组测试完成汇总，披露首次失败、复跑和未验证项。检查 Git 差异，保留无关修改。
- 按用户授权区分提交、推送、安装和发布。同版替换保留回滚副本，发布后重新下载核验。

## 项目结构

```
Sources/
  CLexillaBridge/        Lexilla 的 C 桥接
  CBoostRegexBridge/     Boost regex 的 C 桥接
  NotepadMacCore/        核心:偏好、搜索、语法、插件(AppPreferences.swift 等)
  NotepadMac/            可执行入口:窗口、菜单、UI 交互
Tests/                   核心和应用测试（XCTest、Swift Testing）
patches/lexilla/         构建副本使用的 Lexilla 补丁
patches/scintilla/       构建副本使用的 Scintilla 补丁
scripts/                 构建/打包/验证脚本
upstream/                上游参考源码(gitignore,本地副本)
.github/workflows/release.yml   发版 CI
PARITY_PLAN.md           与上游 Notepad++ 的功能对齐清单
```

## 常用命令

```bash
swift build                  # 构建
swift test                   # 跑测试
swift run                    # 运行 app
```

## 编码约定

- 偏好模块化,避免巨型文件(注意:`AppPreferences.swift` 已偏大,新增功能优先考虑拆分到独立文件)。
- 默认使用简体中文回复用户。
