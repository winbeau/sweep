<div align="center">

<img src="docs/images/logo.png" width="112" alt="Sweep 图标">

# Sweep

**住在菜单栏里的 macOS 磁盘清理工具。能放心清的已经勾好，清了还会长回来的它会告诉你。**

[![Release](https://img.shields.io/github/v/release/winbeau/sweep?color=0A7CFF&label=release)](https://github.com/winbeau/sweep/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/winbeau/sweep/ci.yml?branch=main&label=CI)](https://github.com/winbeau/sweep/actions/workflows/ci.yml)
[![macOS](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](#安装)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/github/license/winbeau/sweep?color=96698A)](LICENSE)

**[在线演示](https://winbeau.github.io/sweep/)** · [English](README.md) · 简体中文

<img src="docs/images/demo.gif" width="420" alt="演示：取消勾选一项、清理、确认、看结果，再切到微信和建议">

<sub>演示用的是编造的数据（<code>SWEEP_DEMO=1</code>），不来自任何真实电脑。</sub>

</div>

## 安装

从[最新版本](https://github.com/winbeau/sweep/releases/latest)下载 **Sweep-&lt;版本&gt;.dmg**，打开后把 **Sweep** 拖进「应用程序」。

应用是 ad-hoc 签名，没有经过苹果公证，所以第一次打开会被 macOS 拦下。运行一次下面这行就行：

```bash
xattr -dr com.apple.quarantine /Applications/Sweep.app
```

也可以先双击一次，再到 **系统设置 › 隐私与安全性** 里点「仍要打开」。

要看到微信和废纸篓，还需要在 **系统设置 › 隐私与安全性 › 完全磁盘访问权限** 里打开 Sweep。不给也能用，只是看不到这两项。

需要 macOS 14 或更高，Apple 芯片和 Intel 都支持。Liquid Glass 界面需要 macOS 26，更早的系统显示为毛玻璃。

<table>
<tr>
<td><img src="docs/images/clean-light.webp" alt="清理页"></td>
<td><img src="docs/images/wechat-light.webp" alt="微信页"></td>
<td><img src="docs/images/advice-dark.webp" alt="建议页，深色模式"></td>
</tr>
</table>

## 怎么用

点菜单栏上的扫帚。第一行字告诉你现在要不要管，下面按「该怎么对待它」分成四段：

| 分段 | 里面是什么 | Sweep 怎么做 |
|---|---|---|
| **放心清** | uv、npm、pip、Homebrew、Cargo、Go、Gradle、Xcode、Chrome 的缓存，各个 Rust 项目的 `target/debug` | 默认勾好，删了会自动重建 |
| **删了就没了** | 废纸篓、下载目录里的安装包、colima 和安卓模拟器 | 不勾，由你逐个挑 |
| **清了还会长回来** | 缓存里已经清过 3 次以上的 | 不勾，告诉你大约几天长回来 |
| **自己决定** | 微信聊天文件、`~/Papers`、已安装的应用，以及受保护位置里的东西 | 只显示，点一下在访达里打开 |

点「清理」后会再确认一次，因为是**永久删除，不进废纸篓**。

- **快捷键**：⌘R 重新扫描，⌘, 设置，⌘1 / ⌘2 / ⌘3 切换页面，Esc 返回或关闭，⌘Q 退出。
- **每天自动扫描**：默认早上 5 点，只看不删，时间可以改。
- **白名单**：不想让它碰的路径，一行一个写进 `~/Library/Application Support/Sweep/whitelist.txt`。

### 微信

不解密数据库，也不需要密钥，只看文件。能清的是缓存、临时文件，以及原图还在的缩略图和高清副本；24 小时内改动过的、被硬链接共享的都跳过。

清理时先移到隔离区，可以还原。隔离区和微信在同一块盘上，所以要等你点「彻底删除」，空间才真正腾出来。微信开着的时候不会执行。

### AI 建议（可选）

支持任何兼容 OpenAI 的接口。写一个 `~/.config/sweep/ai.json`：

```json
{ "base_url": "https://api.deepseek.com", "model": "deepseek-chat", "api_key": "sk-..." }
```

模型通过只读工具自己查数据：各类的大小、清理次数、微信各分类的大小、磁盘剩余。没有删除工具，也不会收到聊天内容、项目名、文件名或路径。

### 命令行

每个版本都附带 `sweep` 命令行：

```bash
sweep scan                    # 扫描，只读；--json 输出 JSON，--fast 只重量变动过的目录
sweep clean                   # 预演「放心清」，加 --yes 才真删，加 --trash 改为移到废纸篓
sweep clean --tier oneTime    # 预演「删了就没了」，同样要 --yes
sweep history                 # 清过几次、多久长回来
sweep insights                # 针对这台电脑的建议
sweep wechat                  # 微信占用；--restore <批次> 还原
sweep index                   # 历次扫描之间的变化；--record 立即记一次
sweep ai --ask                # 让 AI 给建议；--models 列模型，--model <名字> 切换
sweep loginitem install       # 开机自启；uninstall 取消
sweep whitelist               # 查看白名单
```

## 为什么不会误删

- **只删登记过的位置。** 没有「除了黑名单都能删」的逻辑，路径必须正好是 [`Targets.swift`](Sources/SweepCore/Model/Targets.swift) 里登记的目录。
- **保护目录整个拒绝。** 文稿、桌面、图片、邮件、钥匙串、`Library/Application Support` 等，连里面的子目录也不删。
- **不跟随符号链接，不进其它卷。** 指向 NAS 的链接不会被顺着删过去。
- **动手前再查一遍。** 扫描之后目录被换掉、App 又开了，都会停下。
- **不用 `sudo`。** 只碰你的家目录。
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
- 上次结果存在本地，面板打开就有内容，扫描在后台进行。没有轮询，也没有常驻动画。

## 从源码构建

需要 Xcode 26 或更高。

```bash
git clone https://github.com/winbeau/sweep.git
cd sweep
swift build && swift test
./scripts/install.sh                 # 编译并装到 /Applications；加 --login 开机自启
VERSION=0.2.0 ./scripts/release.sh   # 打 dist/*.dmg、*.zip 和 SHA256SUMS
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
  SweepApp/         菜单栏应用（App/ Model/ Views/ Resources/）
  SweepCLI/         sweep 命令行
Tests/              单元测试，删除相关的都在临时家目录里真跑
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
