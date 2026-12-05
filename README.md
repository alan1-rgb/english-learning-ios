# 英语学习 · iOS

SwiftUI 工程骨架，支持 **iOS 16.0+、iPhone、竖屏**。Bundle ID 为 `com.englishlearning.app`，系统显示名称为「英语学习」。使用 XcodeGen 管理工程配置，不提交生成的 `.xcodeproj`。

当前包含五个 Tab（首页 / 学习 / 课文 / 对话 / 词典）、六个模块空页、设计令牌与占位图标。Settings 仅保留视图和 Xcode Preview，不增加第六个 Tab。所有页面只显示标题和空状态文案，没有业务功能、网络请求、数据存储或第三方 iOS 依赖。

## 目录

```text
App/                         App 入口、Tab 定义、根 TabView 和胶囊导航栏
Core/
  Config.swift               API 地址占位常量
  DesignSystem/              Tokens、Dynamic Type 字体修饰器、通用空页
  Networking/                网络层说明占位
  Storage/                   存储层说明占位
Features/
  Home/ Study/ Lessons/      首页、学习、课文空页
  Chat/ Dictionary/ Settings/ 对话、词典、设置空页
Resources/Assets.xcassets/    七组明暗颜色与占位 AppIcon
Tests/                       一个 XCTest 单元测试入口
Scripts/                     资源生成与 Linux 静态校验工具
project.yml                  XcodeGen 配置、Info.plist 属性及共享 Scheme
```

## 在 Mac 上生成和运行

需要 macOS、Xcode 14+（含 iOS 16+ SDK）、XcodeGen 2.38.0+。推荐使用当前稳定版 Xcode。

```sh
brew install xcodegen
xcodegen generate --spec project.yml
open EnglishLearning.xcodeproj
```

选择 `EnglishLearning` Scheme 和已安装的 iPhone 模拟器，然后运行。生成过程会写出 `Resources/Info.plist`，其显示名、竖屏设置、Scene 和启动背景都来自 `project.yml`，请直接修改 YAML。真机运行需要在本地指定自己的 Development Team，仓库没有绑定签名团队。

运行唯一的单元测试：

```sh
# 先列出当前机器实际安装的模拟器，用输出中的 iPhone ID 替换下一条命令的占位符。
xcodebuild -showdestinations -scheme EnglishLearning -project EnglishLearning.xcodeproj
xcodebuild test \
  -project EnglishLearning.xcodeproj \
  -scheme EnglishLearning \
  -destination 'platform=iOS Simulator,id=<已安装的 iPhone 模拟器 ID>' \
  CODE_SIGNING_ALLOWED=NO
```

测试检查五个 Tab 的顺序和 ID 唯一性。上述生成、编译、测试命令需要在 Mac 上执行，当前 Linux 环境未执行它们。

## 设计来源与数值

只读参考的 Web 路径：

- `/data/workspace/english-learning/frontend/src/clients/mobile/styles/mobile.css`：浅色主题、按钮圆角、间距、字号。
- `/data/workspace/english-learning/frontend/src/clients/mobile/components/BottomNav.vue`：导航语义、4pt 间距参考。
- 用户指定的 `/data/workspace/english-learning/frontend/src/styles/` 不存在，未据此推测样式，也未扩大到其他目录搜索。

颜色值在 `Core/DesignSystem/Tokens.swift` 中逐项注明来源，并通过 Asset Catalog 的默认/light 与 dark 变体随系统切换。Web 当前仅定义浅色和两级文字；第三级文字及全部深色值为本次 iOS 初始化补充，待后续设计确认。

| 语义 | 浅色 | 深色 | 来源 |
| --- | --- | --- | --- |
| 主色 | `#245C43` | `#9AC8AB` | Web `--primary`；深色补充 |
| 背景 | `#F6F7F2` | `#121A16` | Web `--bg`；深色补充 |
| 卡片 | `#FFFFFF` | `#1C2821` | Web `--surface`；深色补充 |
| 一级文字 | `#202E29` | `#EDF3EE` | Web `--text`；深色补充 |
| 二级文字 | `#637067` | `#B4C2B7` | Web `--muted`；深色补充 |
| 三级文字 | `#68736A` | `#94A598` | iOS 补充 |
| 主色上的文字 | `#FFFFFF` | `#12271B` | Web 按钮白字；深色补充 |

其他令牌：

- 圆角：卡片 `16`、按钮 `12`、气泡 `18`。按任务约定，卡片使用 `16`，与当前 Web `.mobile-card` 的 `18` 有意不同。
- 间距：`4 / 8 / 12 / 16 / 20 / 24 / 32`，其中 `32` 为补充的大区块间距。
- 字号：`12 / 13 / 14 / 16 / 17 / 20 / 28`，对应 Web tag、small、label、body、h3、h2、h1。`designFont` 使用系统字体和 `@ScaledMetric` 支持 Dynamic Type。
- 标准动画：`spring(response: 0.35, dampingFraction: 0.85)`。
- 页面转场：`easeInOut(duration: 0.25)`，当前只定义令牌。
- Tab 选中动画：`easeOut(duration: 0.30)`，使用 `matchedGeometryEffect` 移动选中胶囊；开启系统“减弱动态效果”后禁用滑动。

TabBar 图片参考 `/data/workspace/figma-cache/anim-refs/tab-bar-18-133.png` 与 `tab-bar-133-295.png`。动画参数来自同目录 `interactive-tab-bar.json`：节点 `133:295 → 133:257 → 133:294` 及 `18:133` 中的实例为 `SMART_ANIMATE / EASE_OUT / 0.30000001192092896s`（旧字段 `300ms`），实现按设计精度归一为 `0.30s`。没有用通用 spring 覆盖该交互参数。

导航栏沿用原稿的悬浮胶囊与移动选中背景，适配为五个中文图文入口。`safeAreaInset` 预留底部空间，按钮至少有 44pt 触控区域，VoiceOver 可识别入口名称和选中状态。参考原图未复制进仓库。

## Linux 静态校验

本次环境没有 Xcode、Swift 或 XcodeGen，使用 **Python 3 + PyYAML 6.0.3** 做 YAML 解析与静态约束检查。安装依赖仅用于开发校验，不是 App 运行依赖：

```sh
uv venv .venv
uv pip install --python .venv/bin/python 'PyYAML==6.0.3'
.venv/bin/python -I Scripts/validate_scaffold.py .
git diff --check
```

检查范围：

- YAML 可解析，iOS 最低版本、iPhone 限制、竖屏、Bundle ID、显示名和测试 Scheme 符合约定。
- 源码目录存在，七组 Asset Catalog 颜色均有明暗变体，数值对应 Tokens 中的注释。
- 所有 `Contents.json` 可解析，图标为完整的 1024×1024、不含 alpha 的 RGB PNG。

**限制：PyYAML 不是 XcodeGen 的 schema 校验器，以上通过不等于工程已生成、Swift 已编译或 XCTest 已通过。** 首次在 Mac 上仍需运行工程生成、编译与单元测试。

建议在模拟器检查五个 Tab 切换、快速连续切换、明暗外观、减弱动态效果、VoiceOver、大字号、小屏 iPhone 的底部安全区，以及旋转后仍保持竖屏。Settings 可以通过 Xcode Preview 检查。

## 资源和配置维护

占位图标由 Python 标准库绘制，采用主色背景和抽象书页，无外部素材或透明通道。Xcode 14+ 根据单个通用 1024px 图标生成设备尺寸。颜色及图标已生成并提交，正常构建不需要 Python。

如需重新生成资源：

```sh
python3 -I Scripts/generate_assets.py Resources/Assets.xcassets
```

该命令会覆盖生成的颜色集和占位图标；替换为正式图标后请勿再次运行。修改主题时同步调整脚本中的 `PALETTE` 和 `Tokens.swift` 的来源注释。

API 地址集中在 `Config.apiBaseURL`，目前为 `https://api.example.invalid`。`.invalid` 是保留的无效域名，当前没有任何代码向它发请求。仓库不保存密钥、token、签名证书或个人配置。
