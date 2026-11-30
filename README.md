# 划词翻译 · SelectionTranslate

macOS 菜单栏英译中工具。选中英文后点击浮出的「翻译」，在同一个窗口逐段对照英文和简体中文。窗口可以移动和缩放，记住上次调整后的大小，两列共用一个滚动区。点击窗口外即可关闭。菜单栏圆角方框里的 **D** 和 **K** 分别表示当前使用 DeepSeek 或 Kimi。

## 安装和使用

1. 在 macOS 13 或更新版本上安装 Command Line Tools 或 Xcode。在项目目录执行 `./Scripts/build-app.sh`，把 `build/SelectionTranslate.zip` 里的 `SelectionTranslate.app` 解压到「应用程序」文件夹并打开。构建产物默认使用本地临时签名。
2. 点状态栏图标，顶部显示当前模型及其推理程度。通过「模型 → 品牌」选择具体模型，再点「设置当前模型的 API 密钥…」。DeepSeek 密钥来自 [DeepSeek 开放平台](https://platform.deepseek.com/)。在「模型 → Kimi」里可选[中国大陆开放平台](https://platform.kimi.com/)、[国际开放平台](https://platform.kimi.ai/)或[中国大陆 Coding Plan](https://www.kimi.com/code/docs/)的模型。请选择与密钥来源一致的菜单项。保存后重新打开密钥窗口，点「测试 API」检查所选模型能否返回译文。
3. 从菜单栏选择「开启辅助功能权限…」，在「系统设置 → 隐私与安全性 → 辅助功能」中允许 SelectionTranslate。看到菜单项打勾后，回到原应用拖选或双击选中英文，再点「翻译」。键盘用 Shift 加方向键扩展选区时也会尝试显示按钮。如果更新本地临时签名的版本后，系统设置仍开启但菜单没有打勾，请移除旧条目，再添加当前的应用程序。
4. 如需随 macOS 登录启动，在菜单栏勾选「登录时自动启动」。

在应用没有暴露可读选区时，可以按 **⌥⇧T** 读取当前选区，也可以先自己复制文字，再点菜单栏「翻译剪贴板」。普通可访问文本走 macOS 辅助功能。对 Safari 和 Chromium 系应用补查网页选区，对微信、终端、预览和 WPS 等应用的部分拖选尝试提供复制入口。需要模拟复制时，只有点翻译按钮或按快捷键才触发，并尽量原样恢复剪贴板。应用、文档和版本的实现会影响选区读取，例如图片中的英文需要先复制成文本。

## 模型与数据

- [DeepSeek V4.1 Flash](https://api-docs.deepseek.com/quick_start/pricing/) 使用 `deepseek-flash`，默认关闭推理。
- [Kimi 开放平台](https://platform.kimi.com/docs/guide/kimi-k3-1-pro-quickstart) 使用 `kimi-k3.1-pro`。[Kimi Coding Plan](https://www.kimi.com/code/docs/kimi-code/models.html) 可选 `k3.1-pro`、`k3.1-pro-highspeed`、`k3`、`k3-256k`、`kimi-for-coding` 和 `kimi-for-coding-highspeed`。可用模型取决于订阅档位。
- 菜单栏的「推理程度」按模型记住选择，灰色表示该模型无法使用此档。Kimi 的可调模型默认选「低」，K2.7 Code Highspeed 由服务端固定开启。Coding Plan 的 K3 和 K3 256K 在关闭推理时会切换到 K2.8 Preview，因此这两个模型的「关闭」显示为灰色。
- 同一 Coding Plan 接口的六个模型共用一把密钥。两个开放平台端点各自保存密钥。升级时，原先保存的 Kimi 密钥继续用于原先选中的接口。
- 密钥保存在 macOS 钥匙串，窗口大小和模型偏好保存在系统偏好设置。选中文本只保留在内存里，点翻译或使用翻译快捷键后才把待译文字交给当前模型。应用不保存翻译历史。
- 状态栏的「使用统计」显示累计 token、各 API 的 token 用量，以及各 API 下模型从触发翻译到首段译文显示的平均耗时，四舍五入到毫秒。长文分批只记一次耗时。「测试 API」及各分批请求的 token 分别计入用量，缺少用量回报的请求会注明。升级后保留累计 token，以新口径开始累计耗时。统计存储于 `~/Library/Application Support/SelectionTranslate/usage.json`。

新增后端可以实现 `TranslationProvider`。兼容 Chat Completions 且支持 JSON 对象输出的 API，可以复用 `ChatCompletionsProvider`，再在 `ModelChoice` 里注册其菜单名称和图标字母。返回结果按片段 ID 校验，缺少或重复片段时会提示重试。

## 开发验证

使用 Xcode 16 或更新版本的 Swift 工具链执行 `swift test --disable-xctest`。测试以模拟 HTTP 响应覆盖两个模型的请求格式、分段、译文对齐和失败处理，无需 API 密钥。
