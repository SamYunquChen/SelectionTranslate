# 划词翻译 · SelectionTranslate

macOS 菜单栏英译中工具。选中英文后点击浮出的「翻译」，每段译文就绪时立即显示，左下角同步更新进度。窗口可以移动和缩放，记住上次调整后的大小。两列共用一个滚动区，由用户手动滚动。点击窗口外即可关闭。菜单栏图标用 **D**、**K**、**G**、**C** 表示 DeepSeek、Kimi、GPT、Claude。

选中一个英文单词时，点击「翻译」会用当前模型查询词条。词条顶部按词性列出可直接对译的中文释义，下面是义项说明、中英例句、词形和用法。选中短语或段落时显示中英对照译文。

## 安装和使用

1. 在 macOS 13 或更新版本上安装 Command Line Tools 或 Xcode。在项目目录执行 `./Scripts/build-app.sh`，把 `build/SelectionTranslate.zip` 里的 `SelectionTranslate.app` 解压到「应用程序」文件夹并打开。构建产物默认使用本地临时签名。
2. 点状态栏图标，顶部显示当前模型及其推理程度。通过「模型 → 品牌」选择具体模型。DeepSeek 和 Kimi 使用「设置当前模型的 API 密钥…」，保存后重新打开窗口可点「测试 API」。GPT 和 Claude 使用本机官方 CLI 的登录状态，可点「检查订阅登录…」。
3. 从菜单栏选择「开启辅助功能权限…」，在「系统设置 → 隐私与安全性 → 辅助功能」中允许 SelectionTranslate。看到菜单项打勾后，回到原应用拖选或双击选中英文，再点「翻译」。键盘用 Shift 加方向键扩展选区时也会尝试显示按钮。如果更新本地临时签名的版本后，系统设置仍开启但菜单没有打勾，请移除旧条目，再添加当前的应用程序。
4. 如需随 macOS 登录启动，在菜单栏勾选「登录时自动启动」。

### 在这台 Mac 上保留辅助功能授权

在用于持续构建的 Mac 上运行一次 `bash Scripts/setup-local-signing.sh`，再运行 `./Scripts/build-app.sh`。脚本为当前用户创建专用的本地签名身份，后续构建会自动复用它。首次从临时签名切换时，请移除旧的辅助功能条目并添加一次新应用。以后用同一签名身份和应用标识符更新同一路径的应用，macOS 就能识别它是同一个应用。

签名身份存放在 `~/Library/Application Support/SelectionTranslate/Signing`。保留这个目录可跨源码清理和重新构建使用同一身份。有 Apple Development 或 Developer ID 签名时，也可以用 `SELECTION_TRANSLATE_SIGN_IDENTITY` 指定。用于公开分发的安装包应使用适合分发的 Apple 签名和公证。

可以按翻译选区快捷键（默认 **⌥⇧T**）读取当前选区，也可以自己复制文字后选择「翻译剪贴板」。普通可访问文本走 macOS 辅助功能。对 Safari 和 Chromium 系应用补查网页选区，对微信、终端、预览和 WPS 等应用的部分拖选尝试提供复制入口。需要模拟复制时，只有点翻译按钮或按快捷键才触发，并尽量原样恢复剪贴板。

在菜单栏打开「设置快捷键…」，可以在同一个窗口修改或清除翻译选区、输入翻译和截图翻译的快捷键。点击对应快捷键，再按下组合键或 F1–F20 即可保存。输入翻译和截图翻译的快捷键默认留空。

### 输入翻译

在菜单栏点「输入翻译…」，或按设置好的输入翻译快捷键打开窗口。输入或粘贴英文，按回车或点「翻译」提交，按 **⇧↩** 换行。结果使用当前模型，在中英对照窗口显示，单词会打开词条。

### 截图翻译

1. 右键点状态栏图标，或在左键菜单里点「截图翻译…」，再拖动框选英文区域。按 Esc 可以取消框选。首次使用时，在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中允许划词翻译。
2. 松开鼠标后，原始 PNG 会写入系统剪贴板，鼠标旁会浮出「翻译」按钮。点击按钮后，才会把这张截图发送给当前选中的 DeepSeek 或 Kimi API，再用同一模型翻译识别出的英文。选中 GPT 或 Claude 时，截图使用上次选择的 DeepSeek 或 Kimi API，初始为 DeepSeek。
3. 设置截图快捷键后，按一下快捷键再拖动框选即可。

## 模型与数据

- [DeepSeek V4.1 Flash](https://api-docs.deepseek.com/quick_start/pricing/) 使用 `deepseek-flash`，默认关闭推理。密钥来自 [DeepSeek 开放平台](https://platform.deepseek.com/)。
- Kimi `kimi-k3.1-pro` 可使用[中国大陆开放平台](https://platform.kimi.com/)或[国际开放平台](https://platform.kimi.ai/)的对应密钥。[中国大陆 Coding Plan](https://www.kimi.com/code/docs/kimi-code/models.html) 可选 `k3.1-pro`、`k3.1-pro-highspeed`、`k3`、`k3-256k`、`kimi-for-coding` 和 `kimi-for-coding-highspeed`，以订阅档位为准。
- GPT 通过本机官方 Codex App Server 的标准输入输出接口流式翻译，一次请求可处理多段。提供 GPT-6.2 Sol、GPT-6.2 Astra 和 GPT-6 Luna。用 `codex login` 登录 ChatGPT 个人订阅。 [Codex 登录说明](https://developers.openai.com/codex/auth/)
- Claude 调用官方 `claude -p`，提供 Claude Sonnet 5.5、Opus 5.5 和 Haiku 5.5。用 `claude auth login` 登录 Claude 个人订阅。Claude Code 流式返回结果。可用模型和额度以账号为准。 [Claude 订阅与程序化调用说明](https://support.claude.com/en/articles/15036540-use-the-claude-agent-sdk-with-your-claude-plan)
- GPT 和 Claude 的 CLI 每次启动时读取 macOS 当前启用的 HTTP/HTTPS 系统代理。切换代理后，下次请求会读取新设置。
- GPT 和 Claude 的每次翻译请求使用独立临时会话。Codex 确认会话只在内存中后才发送原文，进程退出时释放会话。Claude Code 使用 `--no-session-persistence`。查询完成后，本机 CLI 历史里没有可恢复的翻译会话。
- 菜单栏的「推理程度」按模型记住选择，灰色表示该模型无法使用此档。Kimi 的可调模型默认选「低」，K2.7 Code Highspeed 由服务端固定开启。Coding Plan 的 K3 和 K3 256K 在关闭推理时会切换到 K2.8 Preview，因此这两个模型的「关闭」显示为灰色。
- 同一 Coding Plan 接口的六个模型共用一把密钥。两个开放平台端点各自保存密钥。升级时，原先保存的 Kimi 密钥继续用于原先选中的接口。
- 密钥保存在 macOS 钥匙串，窗口大小和模型偏好保存在系统偏好设置。订阅模式直接启动用户安装的官方 CLI，由 CLI 管理登录。应用在点击翻译或使用快捷键后才把待译文字交给当前模型。翻译器不保存翻译历史。
- 状态栏的「使用统计」显示累计 token、各服务的 token 用量，以及各模型从触发翻译到首段译文显示的平均耗时，四舍五入到毫秒。每次翻译只记一次耗时。「测试 API」和各请求的 token 分别计入用量，缺少用量回报的请求会注明。统计存储于 `~/Library/Application Support/SelectionTranslate/usage.json`。

新增后端可以实现 `TranslationProvider`。支持流式响应的后端可以实现 `translateProgressively`，逐段回报就绪的译文。兼容 Chat Completions 且支持 JSON 对象输出的 API 可以复用 `ChatCompletionsProvider`。返回结果按片段 ID 校验，已显示的译文会在失败或重试时保留。

## 开发验证

使用 Xcode 16 或更新版本的 Swift 工具链执行 `swift test --disable-xctest`。测试以模拟 HTTP 响应覆盖请求格式、分段、流式响应、译文对齐和失败处理。
