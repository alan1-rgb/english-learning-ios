# 句行高度与聊天语音修复

## 基线与实现

基线为最新 main `898b2c7`，分支 `fix/lesson-row-height-chat-voice`。

- 课文句行上下各留 10pt，英文目标行高从 20pt 增至 24pt，默认单行约 44pt。背景覆盖留白，展开操作区仍位于句行下方；TextKit 自身坐标、文本下标与长按手势保持一致，换行选区由实际排版计算。
- 聊天录音上传名使用 `recording.mp4`，MIME 仍为 `audio/mp4`，本机 `.m4a` 和原始音频字节不变，兼容后端旧版扩展名白名单。
- 能力检查错误显示 HTTP 状态、网络超时、解码字段、`configured=false` 或 `transcriptionAvailable=false`；不输出服务端原始错误、账号、token 或提供商配置。
- 兼容后端新增的 `visionPending`：语音结果立即生效，看图探测每 3 秒后台刷新、最多 40 次；离页取消，后台刷新不占用录音门控。旧后端省略该字段仍可解码。

## 已确认的接口证据

2026-12-09 使用 2u 的验收账号请求实际后端（凭据只在远端进程内使用）：

- token-login：HTTP 200。
- `/api/v1/ai/conversations/capabilities`：HTTP 200，耗时 90.02 秒。
- 响应为 `configured=true`、`transcriptionAvailable=true`、`visionAvailable=false`、`contextRounds=6`、`maxTextLength=2000`，与 iOS DTO 一致。
- iOS 普通 GET 超时为 30 秒。后端 `ConversationService.capabilities()` 同步等待 `AiClient.visionAvailable()` 的联网探测，造成语音入口因超时关闭；不是转写配置缺失。
- 后端 `MediaStorage.detect()` 接受 MP4/M4A 容器及 `audio/mp4`，却只允许 `.mp4` 后缀，是进入录音后仍会遇到的另一项兼容问题。

后端修复单独走 `english-learning` PR：能力快照立即返回、后台探测看图能力，并兼容 `.m4a`。iOS 的详细错误提示不能替代后端延迟修复。

## 自动验收

- `.venv/bin/python -I Scripts/validate_scaffold.py .`：全绿。
- 新增 `.github/workflows/ios-tests.yml`，仅在 PR 执行 `validate_scaffold` 和全量 `xcodebuild test`，保存 `.xcresult` 与计数摘要。实际结果以 PR 检查为准。
- 原 `ios-ipa.yml` 未修改、未触发；不打包、不发布、不自动合入。
- 新增 XCTest 覆盖三档句行排版、实际 TextKit 测高、换行查词选区、大字体、能力响应兼容、错误诊断、重试恢复、看图后台刷新与离页取消；既有 multipart 测试锁定 `.mp4` 上传名和原始字节。

## 真机待验步骤

以下是交给验收人的操作步骤，**本次未进行真机验证**。

1. 在默认字号打开有单行、长句的课文，确认英文单行约 44pt，逐句点按播放；切换英文、双语、译文，检查中文完整、无裁切。
2. 展开/收起句子操作区，播放切换当前句，检查高亮背景覆盖上下留白，操作按钮没有重叠或误触播放。
3. 长按英文单词，拖动两端手柄跨行扩选，核对高亮、查词气泡锚点和正文一致；滚动后再次选择。用大字体、深色模式复验。
4. 后端修复部署后冷启动聊天能力检查；即使看图提供商缓慢，录音入口也应及时可用。首次允许麦克风，按住录音并松开发送，确认转写、原录音和 AI 回复；滑向「转文字」确认只填草稿、不自动发送。
5. 断网后检查服务，确认提示网络原因；恢复网络点击检查，确认录音恢复。登录失效、能力字段错误、聊天或转写能力关闭分别显示对应原因，不再统一显示“暂不可用”。
6. 语音失败重试使用原文件；切后台/离页停止录音和看图轮询。确认看图后台完成后图片入口可用，并检查键盘输入、图片发送不回归。
