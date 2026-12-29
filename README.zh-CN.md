[English](README.md) | 简体中文 | [Русский](README.ru.md) | [Українська](README.uk.md) | [العربية](README.ar.md) | [Türkçe](README.tr.md) | [Português (Brasil)](README.pt-BR.md)

<div align="center">

  <img src="Assets/purge-iOS-Default-1024x1024@1x.png" width="128" alt="Purge 应用图标" />

  <h1>Purge</h1>

  <p><b>释放 Mac 空间，安全第一。</b></p>

  <p>
    一款免费、开源的原生 Mac 应用，清理 Mac 自己悄悄积累的缓存和垃圾文件。<br/>
    文件默认移到废纸篓，随时可以放回原处。
  </p>

<p>
  <a href="https://purgemac.com"><img src="https://img.shields.io/badge/website-purgemac.com-blueviolet?logo=data:image/svg%2bxml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0ibm9uZSIgc3Ryb2tlPSJ3aGl0ZSIgc3Ryb2tlLXdpZHRoPSIyIiBzdHJva2UtbGluZWNhcD0icm91bmQiIHN0cm9rZS1saW5lam9pbj0icm91bmQiPjxjaXJjbGUgY3g9IjEyIiBjeT0iMTIiIHI9IjEwIi8+PHBhdGggZD0iTTIgMTJoMjAiLz48cGF0aCBkPSJNMTIgMmExNS4zIDE1LjMgMCAwIDEgNCAxMCAxNS4zIDE1LjMgMCAwIDEtNCAxMCAxNS4zIDE1LjMgMCAwIDEtNC0xMCAxNS4zIDE1LjMgMCAwIDEgNC0xMHoiLz48L3N2Zz4K" alt="网站" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/jithin-sabu/purge-app/build.yml?branch=main&label=build" alt="构建状态" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/blob/main/LICENSE"><img src="https://img.shields.io/github/license/jithin-sabu/purge-app?color=blue" alt="许可证：MIT" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><img src="https://img.shields.io/github/v/release/jithin-sabu/purge-app?label=latest&color=red" alt="最新版本" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases"><img src="https://img.shields.io/github/downloads/jithin-sabu/purge-app/total?label=downloads&color=orange" alt="总下载量" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/stargazers"><img src="https://img.shields.io/github/stars/jithin-sabu/purge-app?color=yellow" alt="GitHub Star 数" /></a>
</p>

<p>
  <a href="https://trendshift.io/repositories/64435" target="_blank"><picture><source media="(prefers-color-scheme: dark)" srcset="https://trendshift.io/api/badge/repositories/64435?theme=dark"><img src="https://trendshift.io/api/badge/repositories/64435?theme=light" alt="jithin-sabu/purge-app | Trendshift" width="250" height="55"/></picture></a>
</p>

  <p>
    <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><b>下载</b></a>
    &nbsp;·&nbsp;
    <a href="#安装">安装指南</a>
    &nbsp;·&nbsp;
    <a href="#从源码构建">从源码构建</a>
    &nbsp;·&nbsp;
    <a href="#安全">安全</a>
  </p>

  <img src="Assets/github-hero.png" width="720" alt="Purge 正在扫描 Mac 上可安全清理的缓存" />

</div>

---

> 本应用的简体中文界面基于 [@zihua-zhang](https://github.com/zihua-zhang) 的社区翻译（[Purge-zh](https://github.com/zihua-zhang/Purge-zh)）。如果本文与英文 README 有出入，请以英文 README 为准。
>
> Purge 现在支持英文、简体中文、俄文、土耳其文、阿拉伯文、巴西葡萄牙文和日文，并跟随 macOS 的系统语言。你也可以在“系统设置 > 通用 > 语言与地区 > 应用程序”中单独为 Purge 设置语言。

你的 Mac 里会堆满你从没要过的文件：应用缓存、日志、旧的安装器、构建文件夹、模拟器、早已忘掉的下载，以及很久以前删掉的应用留下的残留文件。Purge 会找出它们，用通俗的话告诉你每一项是什么、能否安全移除，然后一键清理其中安全的项目。

文件会移到废纸篓，Purge 从不清空废纸篓，所以你可以把它们放回原处。少数内容会被永久删除，[哪些内容会移到废纸篓](#哪些内容会移到废纸篓)列出了它们。

## 安装

Purge 需要 macOS 13 或更高版本。

**使用 Homebrew**

```bash
brew install --cask purge
```

**或直接下载**

1. 从[最新版本](https://github.com/jithin-sabu/purge-app/releases/latest)下载 `.dmg`。
2. 打开它，把 Purge 拖到“应用程序”文件夹。
3. 打开 Purge。它已通过 Apple 公证，无需额外步骤即可打开。

<details>
<summary>校验下载文件（可选）</summary>

从 v1.4.0 起，每个版本都附带一个 `.dmg.sha256` 文件。把它下载到 `.dmg` 所在的文件夹，然后在那个文件夹里运行检查。下面的例子用的是“下载”文件夹：

```bash
cd ~/Downloads
shasum -a 256 -c Purgev*.dmg.sha256
```

结果以 `OK` 结尾，说明文件与发布的版本完全一致。

</details>

**完全磁盘访问权限是可选的。** 没有它，Purge 会扫描应用缓存和开发工具。有了它，Purge 还能找到 App Store 应用的缓存、大文件、已安装的应用以及已删除应用的残留文件。Purge 会在首次运行结束时询问。如果之后再授予，请点按 **深入扫描**，再点按 **允许 Purge 访问**，然后在系统设置中打开 Purge 的开关。你随时可以再把它关闭。

## 功能

### 概览

- 用一个条形图显示整个磁盘。已用、可用和总容量直接读取自宗卷，所以和系统设置中的数字一致。
- 每个类别一行，显示它的大小和占磁盘的比例：应用缓存、开发工具、大文件、已安装应用和已删除应用的残留。点按某一行即可打开对应的标签页。
- **其他内容** 会打开磁盘其余部分的只读分布图：你自己的文件、要在其他应用（照片、邮件、废纸篓）中释放的空间，以及由 macOS 管理的内容。
- **清理安全项目** 会在你确认一次后，把所有“可安全清理”的项目移到废纸篓。
- **藏在“系统数据”中** 会显示时间机器本地快照，以及 macOS 27 上的 Apple 智能模型。macOS 没有提供移除这些模型的开关。

### 应用缓存

- `~/Library/Caches` 和沙盒应用容器中的各个应用缓存文件夹，每个都带有应用的名称、图标和一段简短说明。
- 系统垃圾文件：应用日志、崩溃报告、旧的 macOS 安装器，以及残留的 macOS 更新文件。
- 视频编辑软件：Premiere Pro 和 After Effects 共用的媒体缓存、DaVinci Resolve 的渲染缓存，以及 VN 项目。每个项目单独一行，标为“先检查”，包含 VN 复制到其中的片段。只有在 VN 关闭时 Purge 才会移动项目。
- 同一个应用把缓存放在多个位置时，它们会合并显示为一行。

### 开发工具

- Xcode（Derived Data、Archives、Device Support）、Homebrew、npm、pnpm、Yarn、CocoaPods、Gradle、Flutter、Docker Desktop、VS Code、Cursor、JetBrains、Cargo、Terraform 等工具的缓存。
- `xcodebuild -derivedDataPath` 放在 Derived Data 以外的 Xcode 构建文件夹。每个都标为“先检查”，并写明它来自哪个项目。
- Git 工作树：没有未提交内容、提交已在默认分支中或保留在自己分支上的关联工作树。每个都标为“先检查”，附带从它构建的 Xcode 构建文件夹，并按是否已合并分组。在设置中打开“显示 GitHub 上的拉取请求”（默认关闭），即可通过 GitHub CLI 看到哪些拉取请求已关闭或仍在进行。工作树和它在 Git 中的记录会一起移到废纸篓，分支会保留。其中被忽略的文件（如 .env）也会一起移走。有未提交内容、储藏、锁定或正被程序使用的工作树不会列出；Purge 无法安全检查的也不会列出：位于 iCloud 或其他同步文件夹中的，或所在仓库带有子模块、或自带 git 过滤器或合并驱动的。
- iOS 模拟器、模拟器运行时，以及 Xcode 的可选组件 Metal 工具链。
- 你已不再开发的项目中的构建文件夹：`node_modules`、Python 虚拟环境、Rust 的 `target`、Flutter 构建输出、`Pods` 等，按项目分组。项目要闲置多久才显示由你决定，从 1 个月到 2 年不等。闲置时间从项目中任意位置的最后一次改动算起，包括 git 活动。如果项目中正运行着终端或开发服务器，它就不会显示。仍在开发的项目只显示大于 100 MB 的构建文件夹，如 Rust 的 `target`、`.turbo` 和 `.next`，并标为“先检查”。
- 用 `CARGO_TARGET_DIR`、`CARGO_BUILD_TARGET_DIR`（在 `CARGO_TARGET_DIR` 未设置时读取）或 `build.target-dir` 设置的、Cargo 在各个 Rust 项目之间共享的构建文件夹。它标为“先检查”，因为用到它的每个项目都要从头重新构建。Purge 从自身的环境变量、launchd 和 Cargo 自己位于 `$CARGO_HOME`（默认是 `~/.cargo`）的配置文件读取这个设置，不读取 shell 配置文件，也不读取项目里的 `.cargo/config.toml`。这两个变量须是绝对路径：相对路径（如 `../cargo-target`）不会显示条目。
- AI 编程工具留下、所属仓库已不再列出的 git worktree。
- Claude Code 会话：项目文件夹已不存在，或超过“项目闲置多久后视为过期”所设时间未使用的项目的过往对话。每个项目单独一行，标为“先检查”。只有会话会移到废纸篓，项目的记忆笔记会保留。

<p align="center">
  <img src="Assets/readme/dev-tools.png" width="600" alt="开发工具列出的缓存，带有“可安全清理”和“先检查”标签" />
</p>

### 大文件

- 文稿、桌面、下载、影片、音乐和图片中的大文件，以及你添加的任何文件夹或磁盘中的大文件。
- 可以按大小和上次使用时间筛选，也可以按类型筛选：视频、图片、压缩文件、文稿、虚拟机等。
- Parallels、UTM、VMware Fusion、VirtualBox 和 Tart 的虚拟机，每台一行。正在使用的虚拟机不会出现在列表中。
- **安装包** 会列出“下载”和“桌面”中的磁盘映像和安装包，不限大小。
- **重复文件** 会找出逐字节相同的副本，并建议保留哪一份。
- **AI 模型** 按每个模型一行列出本地模型，来源包括 Ollama、LM Studio、Hugging Face 缓存、Whisper、GPT4All、Jan、Draw Things 等。对于 Ollama，显示的大小只计算删除该模型后实际能释放的空间。
- **只在 iCloud 中保留** 会释放 iCloud 文件在这台 Mac 上占用的空间，文件仍保留在 iCloud 中，效果与访达的“移除下载”相同。
- 每一行都可以使用“快速查看”和“在访达中显示”。
- 照片、音乐和其他应用的资料库不会被处理。

<p align="center">
  <img src="Assets/readme/large-files.png" width="600" alt="大文件列出的 AI 模型、大型下载文件和一份重复副本" />
</p>

### 卸载工具

- 连同应用的缓存、偏好设置、容器、已存储的状态、日志和登录助手一起移除应用。如果你自己把应用拖到废纸篓，这些内容都会留下。
- 在移动任何内容之前，检查窗口会列出每一项及其路径和大小。匹配规则很严格，其他已安装应用仍在使用的内容会被保留并标出。
- Purge 会请正在运行的应用退出，从不强制退出。如果应用不肯退出，它就不会被卸载。
- **残留文件** 会找出你已删除的应用留下的文件。**命令行工具** 可以移除通过脚本安装的工具，或通过 Homebrew、npm、pnpm、pipx、uv、Cargo 以及 `go install` 安装的工具。
- 可选：删除应用后立即检查它的残留文件，或在访达中右键点按应用，选择 **使用 Purge 卸载**。

<p align="center">
  <img src="Assets/readme/uninstaller.png" width="600" alt="卸载工具的检查窗口，列出了 VLC 及其残留文件" />
</p>

### 定时清理

- 在 **设置 → 清理** 中打开 **自动清理**，然后选择每周、每月、每 3 个月或自定义间隔。
- 定时清理只处理“可安全清理”的项目，并把它们移到废纸篓。第一次运行时，Purge 会列出它将移动的所有内容，并等你确认。
- 到了清理时间，Purge 会提醒你，并在你下次打开 Purge 时执行清理。它从不在后台清理。
- **设置 → 更新与历史记录** 中的 **清理历史记录** 会显示每次清理、移走了哪些内容以及释放了多少空间。

### 其他地方

- **菜单栏**：一个可选的图标，显示你可以释放多少空间，并可以执行一次安全清理。
- **快捷指令和聚焦**：扫描垃圾文件、清理安全垃圾文件和卸载应用。
- **语言**：英文、简体中文、俄文、土耳其文、阿拉伯文、巴西葡萄牙文和日文。Purge 会跟随你的系统语言。

每项功能和设置的说明都在 [Purge 详细说明](docs/features.md)（英文）中。

## 安全标签

Purge 显示的每个项目都有一个标签和一段通俗易懂的说明。

| 标签 | 含义 |
| --- | --- |
| **可安全清理** | 只包含应用会自行重建的数据，例如缓存或构建文件夹。 |
| **先检查** | 移除它多半没问题，但可能会有代价：重建要花时间、需要重新下载，或者丢失某项设置。请先阅读说明。 |

“清理安全项目”和定时清理只处理“可安全清理”的项目。Purge 不认识的文件夹根本不会显示。

## 哪些内容会移到废纸篓

文件和文件夹会移到废纸篓，Purge 从不清空废纸篓。少数内容无法移到废纸篓，所以 Purge 会将其永久删除。在你选择这些内容的每个地方，Purge 都会注明这一点，并且从不把它们标为“可安全清理”：

- iOS 模拟器和模拟器运行时，通过 Xcode 的 `simctl` 删除
- Xcode 的 Metal 工具链，项目需要时 Xcode 会重新下载
- 时间机器本地快照。Purge 会保留最新的一个、每个备份留下的快照，以及正在使用或受 macOS 保护的快照
- macOS 27 上的 Apple 智能模型，Purge 可以重新下载
- 命令行工具和 Homebrew 应用，前提是你选择通过它们的包管理器移除

如果你在设置中打开**要永久删除清理过的项目时询问**，由你启动的清理完成后，完成界面会在“完成”按钮下方提供**立即删除…**。这个开关默认关闭。确认后，它只删除这次清理移到废纸篓的内容，废纸篓中的其他内容保持不变。文件夹会连同当时里面的所有内容一起删除。需要完全磁盘访问权限。

Docker Desktop 的文件夹会移到废纸篓。Purge 不会运行 `docker system prune`。

## 安全

Purge 会删除文件，所以安全放在第一位。

- **默认移到废纸篓**：除了上面那份简短的列表，Purge 移除的所有内容都会移到废纸篓。
- **只清理白名单内的位置**：Purge 只清理安全白名单上的位置，从不碰它不认识的内容。[安全页面](https://purgemac.com/safety/)列出了每一个位置。
- **删除时再次检查**：在移动任何内容之前，Purge 会再次用安全规则检查每个路径，并对项目文件夹运行 git 和锁文件检查。
- **root 助手默认关闭**：一个以 root 身份运行的小助手，用于处理管理员安装的应用，在你开启之前一直关闭。它的源码在 `PurgeHelper/`。
- **开源且经过签名**：所有删除逻辑都在这个仓库里。应用经过 Apple 公证，任何没有开发者密钥签名的更新都会被 Purge 拒绝。

发现 Purge 能删除某个本不该删除的路径？请通过 [SECURITY.md](SECURITY.md) 私下报告。

## 隐私

- Purge 完全在你的 Mac 上运行。你扫描或清理的任何内容都不会上传。
- Purge 不使用 AI。
- Purge 只在更新时联网：每天检查一次更新，并在你安装更新时下载它；如果你开启了自动安装更新，则会在后台下载。检查只发送 Purge 的版本号，不包含任何关于你或你的 Mac 的信息。你可以在 **设置 → 更新与历史记录** 中关闭检查。

[更多关于隐私的说明](docs/features.md#privacy)（英文）。

## 键盘快捷键

| 快捷键 | 操作 |
| --- | --- |
| ⌘R | 扫描当前标签页 |
| ⇧⌘R | 扫描全部 |
| ⌘1 到 ⌘5 | 前往概览、应用缓存、开发工具、大文件或卸载工具 |
| ⌥⌘1 到 ⌥⌘3 | 显示全部、可安全清理或先检查 |
| ⌘F | 在大文件和卸载工具中搜索 |
| ⌘, | 打开设置 |

## 常见问题

**清理之后还能撤销吗？**
移到废纸篓的内容可以。在你清空废纸篓之前，都可以在访达中使用“放回原处”。**设置 → 更新与历史记录 → 清理历史记录** 会显示每样东西去了哪里。被永久删除的内容无法放回，不过其中一部分可以由 Xcode 或 Purge 重新下载。

**清理会让我的应用出问题吗？**
“可安全清理”的项目是应用会自行重建的数据。清理后第一次启动时，应用可能会因为重建缓存而稍慢一些。“先检查”的项目会说明你可能失去什么。

**为什么 Purge 不清理它找到的所有内容？**
Purge 只清理它确定安全的内容。它不认识的文件夹可能存有设置、密钥或你自己的工作成果，所以 Purge 不会去碰。

**Purge 需要完全磁盘访问权限吗？**
不需要。没有它，你可以使用应用缓存和开发工具。有了它，还可以使用大文件、卸载工具和残留文件。

**怎样更新 Purge？**
Purge 每天检查一次更新，并在安装前显示更新说明。你可以在 **设置 → 更新与历史记录** 中让它自动安装更新，或关闭检查。使用 Homebrew 的话，运行 `brew upgrade --cask purge`。无论哪种方式，你的设置、清理计划和历史记录都会保留。[更多关于更新的说明](docs/features.md#updating)（英文）。

**怎样卸载 Purge？**
在 Purge 菜单中选择 **卸载 Purge…**。Purge 会关闭它在后台运行的所有项目，然后把自己移到废纸篓。你的设置和历史记录会保留，除非你勾选复选框，把它们也移到废纸篓。[更多关于卸载的说明](docs/features.md#uninstalling)（英文）。

## 系统要求

- macOS 13 或更高版本，支持 Apple 芯片或 Intel 处理器
- 完全磁盘访问权限（可选），用于大文件、卸载工具和残留文件
- Xcode（可选），用于 iOS 模拟器和模拟器运行时。如果你删除了 Xcode，Purge 仍能找到它留下的模拟器

## 从源码构建

你需要 Xcode 26 或更高版本，它要求 macOS 15.6 或更高版本。构建出的应用可在 macOS 13 或更高版本上运行。

```bash
git clone https://github.com/jithin-sabu/purge-app.git
cd purge-app
open purge.xcodeproj
```

选择 **purge** scheme 并按 **⌘R**。在 **Signing & Capabilities** 中选择你自己的团队或 **Sign to Run Locally**。命令行构建和测试见 [CONTRIBUTING.md](CONTRIBUTING.md#building-and-testing)（英文）。

## 参与贡献

欢迎提交 bug 报告、安全问题和拉取请求。请先阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。涉及 Purge 能删除哪些内容的改动会经过更严格的审查，这是有意为之。

## 许可证

MIT。详见 [LICENSE](LICENSE)。

## 支持

Purge 是免费的。如果它帮你节省了一些空间，你可以在应用内的 **关于** 界面，或通过 [Buy Me a Coffee](https://buymeacoffee.com/jithinsabu) 支持一下。

<div align="center">

<a href="https://buymeacoffee.com/jithinsabu"><img src="https://img.shields.io/badge/support-Buy_me_a_coffee-FFDD00?style=flat&logo=buymeacoffee&logoColor=white" alt="Buy me a coffee" /></a>

</div>

---

<div align="center">

**Jithin Sabu**

<a href="https://jithinsabu.com"><img src="https://img.shields.io/badge/jithinsabu.com-black?style=flat&logo=safari&logoColor=white" alt="网站" /></a>
<a href="https://linkedin.com/in/jithinsabu"><img src="https://img.shields.io/badge/LinkedIn-0A66C2?style=flat&logo=linkedin&logoColor=white" alt="LinkedIn" /></a>
<a href="https://x.com/sabu_jithin"><img src="https://img.shields.io/badge/X-000000?style=flat&logo=x&logoColor=white" alt="X" /></a>
<a href="mailto:jithin@purgemac.com"><img src="https://img.shields.io/badge/Email-EA4335?style=flat&logo=gmail&logoColor=white" alt="电子邮件" /></a>

</div>
