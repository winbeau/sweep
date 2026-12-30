<div align="center">

<img src="docs/images/logo.png" width="112" alt="Sweep 图标">

# Sweep

**macOS 菜单栏磁盘清理工具。列出缓存、安装包和微信文件的占用，勾选后清理。**

[![Release](https://img.shields.io/github/v/release/winbeau/sweep?color=0A7CFF&label=release)](https://github.com/winbeau/sweep/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/winbeau/sweep/ci.yml?branch=main&label=CI)](https://github.com/winbeau/sweep/actions/workflows/ci.yml)
[![macOS](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](#安装)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/github/license/winbeau/sweep?color=96698A)](LICENSE)

**[在线演示](https://winbeau.github.io/sweep/)** · [English](README.md) · 简体中文

<img src="docs/images/demo.gif" width="420" alt="演示：勾选、清理、确认，再到微信页按类别选择">

<sub>演示使用虚构数据（<code>SWEEP_DEMO=1</code>）。</sub>

</div>

## 安装

从[最新版本](https://github.com/winbeau/sweep/releases/latest)下载 **Sweep-&lt;版本&gt;.dmg**，打开后把 **Sweep** 拖进「应用程序」。

应用使用 ad-hoc 签名，未经苹果公证，首次打开会被 macOS 拦截。运行一次：

```bash
xattr -dr com.apple.quarantine /Applications/Sweep.app
```

也可以先双击一次，再到 **系统设置 › 隐私与安全性** 里点「仍要打开」。

要看到微信和废纸篓，还需要在 **系统设置 › 隐私与安全性 › 完全磁盘访问权限** 里打开 Sweep。不授权时其他功能照常使用。

右键点菜单栏图标，可以打开设置、切换中文和英文。

需要 macOS 14 或更高，Apple 芯片和 Intel 都支持。Liquid Glass 界面需要 macOS 26，更早的系统使用毛玻璃。

<table>
<tr>
<td><img src="docs/images/clean-light.webp" alt="清理页"></td>
<td><img src="docs/images/wechat-light.webp" alt="微信页"></td>
<td><img src="docs/images/files-dark.webp" alt="文件页，深色模式"></td>
</tr>
</table>

## 怎么用

点击菜单栏上的扫帚图标。项目分为五组：

| 分组 | 内容 | 默认 |
|---|---|---|
| **缓存** | uv、npm、pip、Homebrew、Cargo、Go、Gradle、Xcode、SwiftPM、pnpm、Electron、Chrome、飞书的缓存，Rust 和 Swift 项目的编译产物，应用更新残留 | 选中，需要时会重新生成；正在编译或使用的会锁住 |
| **删除后要重新下载** | `node_modules`、Python 虚拟环境、Playwright 浏览器、Android 系统镜像、Xcode 没选用的模拟器镜像 | 不选 |
| **删除后无法恢复** | 废纸篓、下载目录里的安装包、colima 和 Android 模拟器 | 不选，安装包逐个列出 |
| **反复增长的缓存** | 已经清理过 3 次以上的缓存 | 不选，显示大约几天恢复原大小 |
| **其他占用** | 微信、`~/Papers`、应用程序、超过 1 GB 的应用数据和隐藏文件夹，以及受保护位置中的项目 | 仅显示；微信和 Papers 可以点进去看具体文件 |

清理前会再确认一次。文件会**直接删除，不会移到废纸篓**。

- **快捷键**：⌘R 重新扫描，⌘, 设置，⌘1 / ⌘2 / ⌘3 / ⌘4 切换页面，Esc 返回或关闭，⌘Q 退出。
- **每天自动扫描**：默认 5:00，只扫描，不删除，时间可以修改。
- **白名单**：不允许清理的路径，每行一个，写入 `~/Library/Application Support/Sweep/whitelist.txt`。

### 微信

按类别勾选要清理的内容：

| 类别 | 默认 | 说明 |
|---|---|---|
| 缓存和临时文件、缩略图、高清图副本 | 选中 | 缩略图仅限原图还在的 |
| 小程序和网页、旧版本迁移残留 | 不选 | |
| 图片、视频、文件、转发记录中的附件、朋友圈、表情 | 不选 | 可限定 1 个月、3 个月、半年或 1 年前的 |
| 聊天记录和账号数据 | 不可选 | |

清理图片或视频时会保留对应的缩略图。24 小时内修改过的和被硬链接共享的文件会跳过。Sweep 不解密数据库，也不需要密钥。

文件先移到隔离区，可以还原。隔离区和微信在同一块磁盘上，从隔离区删除后空间才会释放。放满 30 天会自动删除，可以在设置里改成 7 天、90 天或从不，也可以随时在微信页手动还原或删除。

微信开着时也可以点「清理」：Sweep 会先询问，允许后退出微信，再自动开始清理。

点类别右边的箭头可以看到具体文件，逐个勾选或打开查看。

### 文件

列出文稿、桌面、下载、`~/Papers` 和微信里的办公文件（PDF、Word、PowerPoint、Excel、iWork、WPS、OpenDocument），找出内容完全相同的副本。

- **去重按内容比较**，不看文件名。建议保留的顺序是：自己整理的文件夹、下载、微信。
- **每个文件都有一条建议**：建议删除、可以删除或建议保留，并写明理由，例如重复、旧版本、安装包、可能需要留存。
- **不会替你勾选。** 点「选中」才会勾上建议删除的文件。
- **清理后立即更新。** 移走的文件马上从所有列表中消失，占用数字随之更新。
- **都能找回。** 微信里的文件移到隔离区，其他文件移到废纸篓。
- 代码和论文项目（有 `.git`、`package.json`、`.tex` 等）不参与去重；只在 iCloud 中、未下载的文件不会读取。

### 硬盘

接着外置硬盘、或有内容搬走过时，会多出「硬盘」页。

<img src="docs/images/disks-choose-light.webp" width="320" alt="搬到硬盘页：每个文件夹写着建议和原因">

- **查看和推出。** 列出每个卷的格式、已用和可用空间。有程序占用时说明是哪个，不强制推出。
- **搬到硬盘。** 找出占地方的文件夹，逐项写明建议和理由。建议搬的默认勾上，确认一次后逐项进行，不能搬的跳过并说明原因。内容放到硬盘的 `Mac/` 文件夹，原位置留软链接，照原来的路径就能打开。
- **搬回电脑。** 已搬走的都列在这一页，勾选后搬回原位置。硬盘没接时会标明。
- **拆开来搬。** 整个不能搬的（如 `~/.claude`、文稿、应用数据）会拆成里面的子文件夹，一个个看能不能搬。缓存单独一栏。
- **留在 Mac。** 在设置里勾选，勾上的文件夹永远不搬。
- **自动搬。** 在设置里打开后，每次后台扫描完把建议搬的搬走。应用把链接换成新文件夹时会重新搬走，旧版本放在硬盘的 `Mac-旧版本/`。可能是合同证件的、拿不准的从不自动搬。
- **只量变过的。** 文件夹大小和建议存在本机数据库里，点开就能看到，只重新量变过的文件夹。不到 512 MB 的不列出。
- **强制退出。** 应用正在使用的，可以由 Sweep 退出应用、搬走、再重新打开。没保存的内容会丢失，所以会先确认。
- **链接都记在数据库里：** `~/Library/Application Support/Sweep/links.sqlite`，附每次搬动的经过。
- **格式化。** 可选 APFS（只适合 Mac）或 ExFAT（Windows、安卓也能读，不能放搬来的内容）。要输入当前卷名才能开始；硬盘上有搬来的内容时不能格式化。

默认留在 Mac 的：最近几天还在写的、编译产物、`node_modules`、命令行工具、uv 和 pnpm 的缓存、带更新程序的应用数据、可能有合同或证件的文件夹，以及设置里「留在 Mac 的文件夹」。沙盒应用的数据、密钥和系统文件夹不能搬。

搬走后，硬盘上就是唯一一份，时间机器默认也不备份外置硬盘。

### 模型（可选）

不配置也有建议。按 ⌘, 填写接口地址和密钥，点「保存」后会自动拉取模型列表，模型可以从列表里选，也可以直接输入。配置后，建议会按文件名写得更具体，支持兼容 OpenAI 的接口，也支持本机的 Ollama 和 LM Studio。

第一次使用前会询问是否允许发送文件名。允许后会发送文件名、大小、日期和所在的大类（文稿、下载、微信等），以及清理项目的名称和大小；选要搬到硬盘的内容时，会发送文件夹的名称、大小、日期、类别和其中几个文件名，模型只能把「建议搬」改成留在 Mac。不发送文件内容和完整路径。模型只能给建议，不能操作文件。

配置保存在 `~/.config/sweep/ai.json`，仅本人可读。

### 命令行

每个版本都附带 `sweep` 命令行：

```bash
sweep scan                    # 扫描，只读；--json 输出 JSON，--fast 只重量变动过的目录
sweep clean                   # 预览缓存；--yes 执行删除，--trash 改为移到废纸篓
sweep clean --tier oneTime    # 预览「删除后无法恢复」的项目，同样需要 --yes
sweep history                 # 清理次数和恢复原大小的间隔
sweep insights                # 针对这台电脑的建议
sweep wechat                  # 微信占用；--restore <批次> 单独还原一批
sweep index                   # 历次扫描之间的变化；--record 立即记一次
sweep files                   # 办公文件和重复项；--duplicates 列出每一组
sweep advise --ask            # 让模型给建议；--models 列模型，--model <名字> 切换
sweep move                    # 预览建议搬到外置硬盘的；--yes 执行，--all 连留下的和原因一起列出。可以反复运行
sweep moved                   # 搬到外置硬盘的内容；claim <路径…> 把手工建的链接记进来
sweep loginitem install       # 开机自启；uninstall 取消
sweep whitelist               # 查看白名单
```

## 安全

- **清理页只删登记过的位置。** 没有「黑名单之外都能删」的逻辑，路径必须正好是 [`Targets.swift`](Sources/SweepCore/Model/Targets.swift) 里登记的目录。
- **保护目录不会被清理。** 文稿、桌面、图片、邮件、钥匙串、`Library/Application Support` 等，包括其中的子目录；唯一的例外是 Claude 虚拟机里能重新下载的镜像，会话数据会保留。文稿和桌面里的文件只有在文件页逐个勾选后，才会移到废纸篓。
- **移走重复文件前会核对。** 保留的那份不在了或被改过，就不动它的副本。
- **不跟随符号链接，不进其它卷。** 指向 NAS 的链接不会被处理。
- **删除前再次检查。** 扫描之后目录被替换或应用重新打开，都会停止。
- **搬到硬盘先比对再删原件。** 复制后从硬盘上读出来逐个文件比对，一致才换成链接。中途取消、拔盘或崩溃，原件都在，下次启动会接着收拾。
- **只格式化外置的物理硬盘。** 内置盘、启动盘、磁盘镜像一律拒绝；动手前再核对一遍是不是确认时的那块。
- **不用 `sudo`。** 只处理个人文件夹和你选的外置硬盘。
- **每次清理都有记录**，在 `~/Library/Application Support/Sweep/history.jsonl`。

## 性能

在一台有 6 个性能核的 Apple 芯片 Mac 上实测，扫描范围约 100 万个文件：

| | v0.1（调用 `du`） | 现在 |
|---|---:|---:|
| 完整扫描 | 15.4 秒 | 3.3–4.7 秒 |
| 没有变动时再次扫描 | 15.4 秒 | 约 0.05 秒 |
| 空闲 20 秒用掉的 CPU | — | 测不出（0.00 秒） |
| 内存占用 | — | 16 MB |

做法：

- 用 `getattrlistbulk` 一次取回一批文件的大小，6 个线程共用一个目录队列，大目录不会拖住整体。结果和 `du` 逐字节一致，有测试对照。
- 再次打开面板时，先问系统的文件事件日志哪些目录动过，没动过的沿用上次的大小。手动和每日扫描始终完整测量。
- 清理后先从列表和数字里减掉移走的文件，再在后台只测量动过的目录，并更新本机索引。
- 上次结果存在本地，面板打开就有内容，扫描在后台进行。没有轮询，也没有常驻动画。

## 从源码构建

需要 Xcode 26 或更高。

```bash
git clone https://github.com/winbeau/sweep.git
cd sweep
swift build && swift test
./scripts/install.sh                 # 编译并装到 /Applications；加 --login 开机自启
VERSION=0.3.3 ./scripts/release.sh   # 打 dist/*.dmg、*.zip 和 SHA256SUMS
```

## 目录结构

```
Sources/
  SweepCore/        内核，不含界面
    Model/          目标登记表、数据结构
    Scan/           并行遍历、增量判断、扫描
    Clean/          安全校验、删除
    WeChat/         微信分类规则与隔离区
    Storage/        清理记录、历次快照、建议、定时
    AI/             兼容 OpenAI 的调用与只读工具
    Files/          文件清单、去重、逐个文件的建议
    Disks/          外置硬盘：查看、搬动、推出、格式化
  SweepApp/         菜单栏应用（App/ Model/ Views/ Resources/）
  SweepCLI/         sweep 命令行
Tests/              单元测试，删除相关的在临时目录中实际执行
scripts/            打包、安装、发布、生成截图
site/               演示站，推到 main 自动部署
docs/               设计说明和图片
tools/              独立小工具
```

设计取舍见 [docs/design.md](docs/design.md)。

## 致谢

- 微信文件的分类和跳过规则参照 [wxkit](https://github.com/liusheng22/wxkit)（MIT）。
- 安全模型借鉴 [Dusty](https://github.com/yagcioglutoprak/dusty) 和 [Mole](https://github.com/tw93/Mole) 的思路，没有使用它们的代码。

## 许可证

[MIT](LICENSE)
