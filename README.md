# 轻枢 QingShu

一个安静的 macOS 菜单栏小工具，把几件常用操作收在一起：

- **启动器**：搜索并打开应用、文件和轻枢自己的命令，支持拼音和首字母。
- **窗口布局**：用轮盘或快捷键把窗口放到半屏、四角，或者最大化、居中、恢复原大小。
- **截图与 OCR**：截图后可以标注（箭头、矩形、椭圆、画笔、文字、马赛克）、贴在屏幕上，或识别图中文字。
- **翻译**：划词翻译、截图翻译。

所有快捷键默认不绑定，需要时在设置里自己选。

## 系统要求

- macOS 14 或更新版本
- Apple 芯片（M 系列）的 Mac
- 已安装「命令行开发工具」（下面第 1 步会说明怎么装）

## 安装

有两种方式：

- **直接下载**：到 [Releases](https://github.com/luzhu9/QingShu/releases/latest) 下载 `QingShu-x.y.z.zip`，解压后拖到「应用程序」。第一次打开会被 macOS 拦截，需要到 **系统设置 → 隐私与安全性** 里点「仍要打开」。这种方式**每次更新后都要重新授权「辅助功能」**。
- **自己编译（推荐）**：按下面的步骤操作，大约需要几分钟，以后更新不用重新授权。

**1. 安装命令行开发工具**（装过就跳过）。打开「终端」，运行：

```bash
xcode-select --install
```

**2. 下载源码并安装：**

```bash
git clone https://github.com/luzhu9/QingShu.git
cd QingShu
bash Scripts/install-signed-app.sh
```

第一次安装时，脚本会在你的 Mac 上生成一张只给轻枢用的签名证书「QingShu Local Signing」，macOS 会弹窗让你输入登录密码来信任它。这张证书只存在你的钥匙串里，只对你这台 Mac 有效。

装好后，轻枢会出现在 `~/Applications/轻枢.app`，并自动打开。菜单栏里的小梳子图标就是入口，它没有 Dock 图标。

**更新：**

```bash
cd QingShu
git pull
bash Scripts/install-signed-app.sh
```

因为每次都用同一张证书签名，更新后不用重新授权。

> **为什么推荐自己编译？** 下载的 App 没有苹果开发者签名，macOS 会拦截，而且每次更新都要重新授权「辅助功能」。自己编译时会用你本机的证书签名，可以免费避开这两个问题。

### 自动更新

- **直接下载版**：从 **0.3.4** 起内置应用内自动更新（菜单栏「检查更新…」或 **设置 → 关于**），会在软件内提示下载、校验证书与 EdDSA 签名并自动重启完成升级。
- **0.3.3 及更早的下载版**：尚未内置自动更新，请先到 [Releases](https://github.com/luzhu9/QingShu/releases/latest) 手动下载一次 `0.3.4` 或更新版本覆盖安装，之后即可使用应用内更新。
- **自己编译安装的版本**：默认不启用应用内自动更新（防止被不同签名证书的发布版覆盖导致「辅助功能」授权失效），请继续通过 `git pull` 后运行 `bash Scripts/install-signed-app.sh` 更新。

## 权限

轻枢只在用到某个功能时才需要对应权限，不用的功能不需要授权。

| 功能 | 需要的权限 |
|---|---|
| 启动器、组合键快捷键（如 ⌥Space） | 不需要 |
| 窗口布局、连按修饰键（如双击 ⌥）、划词翻译 | 辅助功能 |
| 截图、截图 OCR、截图翻译 | 屏幕录制 |

在 **设置 → 权限与状态** 里可以看到每项权限的状态，没授权时有修复向导一步步带你去系统设置里打开。

## 翻译设置

轻枢会按顺序选择翻译方式：

1. **自定义 AI 接口**：在 **设置 → 截图与 OCR** 里填写兼容 OpenAI Chat Completions 格式的接口地址、模型名和 API Key。API Key 存在钥匙串里。
2. **本机 Magpie 网关**：如果你的电脑上运行着 Magpie（`http://127.0.0.1:3425/v1`），会自动使用。
3. **macOS 系统翻译**：以上都没有时，使用系统自带的离线翻译。只能翻译，不能用「解释一下」。

## 卸载

1. 在菜单栏退出轻枢，然后删除 `~/Applications/轻枢.app`。
2. 如需删除设置：删除 `~/Library/Application Support/QingShu`。
3. 如需删除证书：打开「钥匙串访问」，在「登录」钥匙串里找到「QingShu Local Signing」并删除。
4. 在「系统设置 → 隐私与安全性」里，把轻枢从「辅助功能」和「屏幕录制」列表中移除。

## 开发

需要 Swift 6 工具链。不需要完整的 Xcode。

```bash
swift build                      # 编译
swift run CoreChecks             # 核心逻辑测试
bash Scripts/check-panels.sh     # 面板测试（需要在已登录的桌面上运行）
bash Scripts/check-capture.sh    # 截图与 OCR 测试
bash Scripts/check-window.sh     # 窗口布局测试
bash Scripts/build-app.sh        # 只构建 App 到 out/，不安装
```

| 位置 | 内容 |
|---|---|
| `CoreKit/` | 与界面无关的核心逻辑：模块注册、配置读写、快捷键、搜索、窗口布局计算 |
| `App/macOS/` | 快捷键注册、权限、设置窗口 |
| `App/Modules/` | 各功能模块：启动器、文件搜索、窗口布局、截图与翻译 |
| `Scripts/` | 构建、签名、安装和测试脚本 |
| `Tests/` | 测试 |

配置文件在 `~/Library/Application Support/QingShu/config.json`。

如果你有苹果开发者证书（Apple Development 或 Developer ID Application），构建脚本会优先使用它；有多个时用环境变量 `QINGSHU_SIGN_IDENTITY` 指定证书指纹。

### 发布与密钥维护（维护者）

1. **首次准备 EdDSA 公私钥**：运行 `bash Scripts/setup-update-keys.sh`，将输出的公钥写入 `Packaging/update-public-key.txt`（私钥保留在登录钥匙串，切勿提交）。
2. **立即备份密钥**：运行 `bash Scripts/backup-release-keys.sh <安全备份目录>` 导出「QingShu Local Signing」`.p12` 与 Sparkle EdDSA 私钥并离线加密保存。**这两份密钥任一丢失，都将无法再给现有用户推送应用内更新。**
3. **演练与发布**：先用 `bash Scripts/release.sh <版本号> --dry-run` 本地验证构建、签名与 `appcast.xml`；确认无误后在干净的 `main` 分支执行 `bash Scripts/release.sh <版本号> --notes-file <发布说明.md>`。

## 许可

[MIT](LICENSE)。图标来自 [Kubai Icons](https://icons.kubai.design/)（MIT），见 [Packaging/ThirdPartyNotices.md](Packaging/ThirdPartyNotices.md)。
