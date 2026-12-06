# 英语学习 · iOS

SwiftUI 工程骨架，支持 **iOS 16.0+、iPhone、竖屏**。Bundle ID 为 `com.englishlearning.app`，系统显示名称为「英语学习」。使用 XcodeGen 管理工程配置，不提交生成的 `.xcodeproj`。

当前包含登录页、Keychain 会话持久化、五个 Tab（首页 / 学习 / 课文 / 对话 / 词典）、设计令牌、占位图标和 Foundation JSON/SSE 网络层。首页右上角可以进入设置并退出登录，不增加第六个 Tab；学习等业务页面仍为占位。没有第三方 iOS 依赖。

## 目录

```text
App/                         App 入口、会话路由、401 监听、Tab 和胶囊导航栏
Core/
  Config.swift               API origin 配置
  DesignSystem/              Tokens、Dynamic Type 字体修饰器、通用空页
  Networking/                JSON / SSE 客户端、错误模型、401 通知与只读 token 协议
  Storage/                   KeychainTokenStore 与可写会话存储协议
Features/
  Auth/                      登录页、登录/登出服务和会话状态
  Home/ Study/ Lessons/      首页、学习、课文空页
  Chat/ Dictionary/ Settings/ 对话、词典、设置与登出入口
Resources/Assets.xcassets/    七组明暗颜色与占位 AppIcon
Tests/                       导航、网络、Keychain、认证状态与通知链路测试
Scripts/                     资源生成与 Linux 静态校验工具
project.yml                  XcodeGen 配置、Info.plist 属性及共享 Scheme
```

## 在 Mac 上生成和运行

需要 macOS、Xcode 14.3+（含 iOS 16+ SDK，支持 XCTest 异步 expectation）、XcodeGen 2.38.0+。推荐使用当前稳定版 Xcode。

```sh
brew install xcodegen
xcodegen generate --spec project.yml
open EnglishLearning.xcodeproj
```

选择 `EnglishLearning` Scheme 和已安装的 iPhone 模拟器，然后运行。生成过程会写出 `Resources/Info.plist`，其显示名、竖屏设置、Scene 和启动背景都来自 `project.yml`，请直接修改 YAML。真机运行需要在本地指定自己的 Development Team，仓库没有绑定签名团队。

运行全部单元测试（包括网络层的 URLProtocol mock 测试，不访问真实 API）：

```sh
# 先列出当前机器实际安装的模拟器，用输出中的 iPhone ID 替换下一条命令的占位符。
xcodebuild -showdestinations -scheme EnglishLearning -project EnglishLearning.xcodeproj
xcodebuild test \
  -project EnglishLearning.xcodeproj \
  -scheme EnglishLearning \
  -destination 'platform=iOS Simulator,id=<已安装的 iPhone 模拟器 ID>' \
  CODE_SIGNING_ALLOWED=NO
```

测试检查五个 Tab 的顺序和 ID 唯一性，并覆盖 JSON 成功解码、401/500、请求编码、鉴权、错误分类、SSE 多事件和半行拼接、续传参数、取消连接及不自动重试/重连。新增认证测试覆盖真实 Keychain 存取/更新/删除、可访问级别、登录成功/失败/取消、防重复提交、启动恢复、持久化失败、登出 204/离线/错误、401 通知和旧凭据保护。所有网络测试使用 URLProtocol mock，不访问部署环境。

**本机为 Linux，缺少 Swift、Xcode、XcodeGen 和 iOS SDK，未执行工程生成、Swift 编译、XCTest 或模拟器验证。上述测试源码须交由后续 macOS CI 或开发机执行。当前仓库尚未配置 GitHub Actions workflow，创建 PR 本身不会自动产生编译结果。**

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

建议在模拟器检查五个 Tab 切换、快速连续切换、明暗外观、减弱动态效果、VoiceOver、大字号、小屏 iPhone 的底部安全区，以及旋转后仍保持竖屏。Settings 可通过首页右上角入口或 Xcode Preview 检查。

## 资源和配置维护

占位图标由 Python 标准库绘制，采用主色背景和抽象书页，无外部素材或透明通道。Xcode 14+ 根据单个通用 1024px 图标生成设备尺寸。颜色及图标已生成并提交，正常构建不需要 Python。

如需重新生成资源：

```sh
python3 -I Scripts/generate_assets.py Resources/Assets.xcassets
```

该命令会覆盖生成的颜色集和占位图标；替换为正式图标后请勿再次运行。修改主题时同步调整脚本中的 `PALETTE` 和 `Tokens.swift` 的来源注释。

API 地址集中在 `Config.apiBaseURL`，默认使用已部署环境 `https://8080-agq2et255d5pwluuxx7enyot6e.instabox.tech`。该值为 origin，不含 `/api/v1`；业务服务传入 `api/v1/...` 路径，避免重复拼接。仓库不保存密钥、token、签名证书或个人配置。

## 登录与会话

- 登录发送 `POST /api/v1/auth/token-login`，JSON 字段为 `username` 和 `password`。200 响应读取顶层 `token`、`tokenType` 和 `expiresAt`；按后端契约校验 43 位 Base64URL token 与 `Bearer` 类型。用户名去掉首尾空白，密码原样发送。
- token 存入 Keychain（`kSecAttrAccessibleAfterFirstUnlock`）成功后才进入主界面；密码不持久化。令牌有效期 30 天，不自动续期，不预先发起在线校验；启动只读 Keychain，有 token 直接进入主界面。
- 登录 401 显示「用户名或密码不正确」。加载时禁用表单，并在状态层拒绝重复提交；其他错误使用通用文案，不直接显示服务端内部错误正文。
- APIClient/SSEClient 在收到 401 响应头时发布 `.apiUnauthorized`，App 根页面监听并清 Keychain、回登录。通知带进程内的请求凭据及随机会话代次，均不记录日志；旧会话迟到的响应不会清掉新登录。即使同一会话的业务请求因存储暂不可读而没有 Bearer，其 401 仍触发清理。
- 首页右上角进入设置，退出登录调用 `POST /api/v1/auth/token-logout`，携带 Bearer，接受 204 空响应。请求失败或离线也删除本地 token，并提示服务器撤销未确认；再次登录使用新 token。Keychain 删除失败会阻止继续访问主界面，显示可重试的清理入口，不宣称删除成功。
- 正式网络 session 使用 ephemeral 配置、禁用 Cookie/URLCache，不需要 Cookie/CSRF，不把登录响应缓存到磁盘。`InMemoryTokenStore` 仅用于测试和预览。

登录页只读参考 `frontend/src/clients/mobile/pages/LoginPage.vue` 与 `clients/mobile/styles/mobile.css`：最大宽度 440、标题 28、主按钮最小高度 48，沿用主色、背景、卡片和中文品牌文案。卡片圆角继续使用工程的 16pt 令牌；深色颜色沿用 iOS 补充规范。本次仅实现登录，不增加 Web 注册切换入口。

人工验收建议：首次无 token 显示登录、正确密码登录并重启保留会话、错误密码展示精确文案、快速重复提交只发一次请求、业务 401 回登录、设置退出后重启仍未登录；另检查小屏键盘避让、深色模式、Dynamic Type 和 VoiceOver。

网络层的调用示例、错误体约定、SSE 续传/取消规则和测试范围见 [Core/Networking/README.md](Core/Networking/README.md)。两个客户端均只发起一次请求，不自动重试 GET 或重连 SSE；是否再次请求由调用方决定。
