# wechat-warehouse：微信数据仓库 + 清理建议

独立的 Python 小工具，Sweep 应用本身不依赖它。

把 wxkit 产出的消息索引 / 文件快照缝成一张可查询的库，并从**规则**生成清理建议。

```
schema.sql     表结构：chats / messages / files / suggestions / clean_*
suggest.py     规则引擎：从 files 表算建议，落 suggestions 表
```

## 用法

```bash
python3 suggest.py                # 生成并打印建议（默认库在 ~/Library/Application Support/WeChatWarehouse/warehouse.sqlite）
python3 suggest.py --json         # 机器可读
python3 suggest.py --db path.db   # 指定库
```

## 建议规则

| 规则 | 触发 | 置信度 |
|---|---|---|
| R1 一年前的视频 | `kind='video'` ∧ `mtime<1y` ∧ 有归属 | high |
| R2 缓存/临时 | `kind∈(cache,temp)` | high |
| R3 原图仍在的缩略图 | `thumb` 的 `md5` 能在 `img-orig` 找到 | high |
| R4 重复文件 | 同 `md5` 多余副本 | medium |
| R5 无归属 | `chat_username IS NULL` | **不删**（low，提示保留） |
| R6 超大单文件 | `bytes>200MB` | low（逐个看） |
| R7 迁移残留 | `kind='migrate'` | medium |
| R8 一年前文件/图片 | `kind∈(file,attach)` ∧ `mtime<1y` ∧ 有归属 | medium |

**建议是数据**（`suggestions` 表一行），不是聊天里的一句话。
每条都带：可复现的 `scope_json`、`bytes`、`confidence`、`consequence`、`action`（wxkit 命令）。

LLM 能做的：把用户意图翻译成过滤条件、给建议排序、写解释。
LLM 不能做的：新增候选、改字节数、绕过门禁、直接执行。

## 数据来源

- `messages.index.db` ← `wxkit index build --with-fts`
- `storage-snapshots/*.json` ← `wxkit storage …`
- 文件→会话归因 ← `message_resource.db`（wxkit 做）
- 清理记录 ← `quarantine/<batch>/{manifest,journal,restore}.jsonl`

## 注意

- `messages.index.db` 是明文，**别进同步盘 / Git**
- 建议只是建议，执行仍走 `wxkit clean run`（隔离区）→ `verify` → `restore`/`gc`
