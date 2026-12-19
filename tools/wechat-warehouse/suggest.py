#!/usr/bin/env python3
"""从微信数据仓库生成清理建议。

规则先筛（可复现），建议落库，LLM 只负责排序和解释，不碰数据。
用法: python3 suggest.py [--db PATH] [--json]
"""
import json
import os
import sqlite3
import sys
import time

DEFAULT_DB = os.path.expanduser(
    "~/Library/Application Support/WeChatWarehouse/warehouse.sqlite")

CONSEQUENCE = {
    "video": "清理后这些视频在微信里显示「已过期或被清理」，文字记录不受影响；隔离区未 gc 前可还原",
    "file": "清理后这些文件在微信里显示「已过期或被清理」，文字记录不受影响；隔离区未 gc 前可还原",
    "attach": "清理后对应的图片/表情显示「已过期或被清理」，文字记录不受影响；隔离区未 gc 前可还原",
    "thumb": "只清缩略图，原图仍在本机；微信可能重新生成缩略图",
    "cache": "无影响，微信会重建",
    "temp": "无影响，微信会重建",
}

def human(n):
    for unit, div in (("GiB", 1 << 30), ("MiB", 1 << 20), ("KiB", 1 << 10)):
        if n >= div:
            return f"{n/div:.1f} {unit}"
    return f"{n} B"

def ensure(db):
    with open(os.path.join(os.path.dirname(__file__), "schema.sql"), encoding="utf-8") as f:
        db.executescript(f.read())

def insert(db, sid, title, scope, nbytes, count, conf, reason, kind, action):
    db.execute(
        """INSERT INTO suggestions
           (id, created_at, title, scope_json, bytes, count, confidence,
            reason, consequence, reversible, action, status)
           VALUES (?,?,?,?,?,?,?,?,?,?,?, 'new')
           ON CONFLICT(id) DO UPDATE SET
             title=excluded.title, scope_json=excluded.scope_json,
             bytes=excluded.bytes, count=excluded.count,
             confidence=excluded.confidence, reason=excluded.reason,
             consequence=excluded.consequence, action=excluded.action""",
        (sid, int(time.time()), title, json.dumps(scope), nbytes, count, conf,
         reason, CONSEQUENCE.get(kind, ""), 1, action))

def generate(db, now=None):
    now = now or int(time.time())
    cut = now - 365 * 86400

    # R1 一年前的视频
    for r in db.execute(
        """SELECT COALESCE(SUM(bytes),0), COUNT(*) FROM files
           WHERE kind='video' AND mtime<? AND chat_username IS NOT NULL""", (cut,)):
        n, c = r
        if c:
            insert(db, "video-old-year", "一年前的聊天视频", {"kind": ["video"], "before": "1y", "attributed_only": True},
                   n, c, "high",
                   f"{human(n)} / {c} 个；归属会话明确；最早一年前",
                   "video", "wxkit clean plan --kind video --before <1年前日期> --details")

    # R2 缓存与临时
    for r in db.execute(
        """SELECT COALESCE(SUM(bytes),0), COUNT(*) FROM files WHERE kind IN ('cache','temp')"""):
        n, c = r
        if c:
            insert(db, "cache-temp", "缓存与临时文件", {"kind": ["cache", "temp"]},
                   n, c, "high", f"{human(n)} / {c} 个；wxkit 建议集，删了微信会重建",
                   "cache", "wxkit clean plan --kind cache,temp --details")

    # R3 能确认原图还在的缩略图
    for r in db.execute(
        """SELECT COALESCE(SUM(t.bytes),0), COUNT(*) FROM files t
           WHERE t.kind='thumb' AND t.md5 IS NOT NULL AND EXISTS (
             SELECT 1 FROM files o WHERE o.kind='img-orig' AND o.md5=t.md5)"""):
        n, c = r
        if c:
            insert(db, "thumb-with-orig", "原图仍在的缩略图", {"kind": ["thumb"], "only_if_original_present": True},
                   n, c, "high", f"{human(n)} / {c} 个；对应原图仍本机",
                   "thumb", "wxkit clean plan --kind thumb --details")

    # R4 重复文件（同 md5）：只算"多余的副本"，保留每组的第一个
    for r in db.execute("""
        SELECT COALESCE(SUM(CASE WHEN rn > 1 THEN bytes ELSE 0 END),0),
               COUNT(*) - COUNT(DISTINCT md5)
        FROM (
          SELECT md5, bytes,
                 ROW_NUMBER() OVER (PARTITION BY md5 ORDER BY mtime DESC, rel) AS rn
          FROM files WHERE md5 IS NOT NULL
        )"""):
        extra_bytes, extra = r
        if extra and extra > 0:
            insert(db, "duplicates", "重复文件（同 md5）", {"duplicates_only": True},
                   extra_bytes, extra, "medium",
                   f"多会话引用 / 硬链接 {extra} 份多余副本；每组保留一份",
                   "attach", "wxkit clean plan --kind attach --details")

    # R5 无归属（不删，只提示）
    for r in db.execute(
        """SELECT COALESCE(SUM(bytes),0), COUNT(*) FROM files
           WHERE chat_username IS NULL AND kind IN ('video','file','attach')"""):
        n, c = r
        if c:
            insert(db, "orphan-keep", "无归属文件（建议保留）", {"attributed_only": True},
                   n, c, "low", f"{human(n)} / {c} 个；不知道来自哪个会话，删了无从判断是谁的",
                   "file", "")

    # R6 超大单文件
    for r in db.execute(
        """SELECT COALESCE(SUM(bytes),0), COUNT(*) FROM files WHERE bytes > 200*1024*1024
           AND kind IN ('video','file')"""):
        n, c = r
        if c:
            insert(db, "large-single", "单个超过 200MB 的文件", {"min_bytes": 200 * 1024 * 1024},
                   n, c, "low", f"{human(n)} / {c} 个；建议逐个看过再决定",
                   "file", "")

    # R8 一年前的文件/图片
    for r in db.execute(
        """SELECT COALESCE(SUM(bytes),0), COUNT(*) FROM files
           WHERE kind IN ('file','attach') AND mtime<? AND chat_username IS NOT NULL""", (cut,)):
        n, c = r
        if c:
            insert(db, "file-old-year", "一年前的文件与图片", {"kind": ["file", "attach"], "before": "1y"},
                   n, c, "medium", f"{human(n)} / {c} 个；归属会话明确、一年未动",
                   "file", "wxkit clean plan --kind file --before <1年前日期> --details")

    # R7 迁移残留
    for r in db.execute(
        """SELECT COALESCE(SUM(bytes),0), COUNT(*) FROM files WHERE kind='migrate'"""):
        n, c = r
        if c:
            insert(db, "migrate-leftover", "版本迁移残留", {"kind": ["migrate"]},
                   n, c, "medium", f"{human(n)} / {c} 个；迁移目录，先核对",
                   "file", "wxkit clean plan --kind migrate --details")

    db.commit()

def main():
    dbp = DEFAULT_DB
    args = sys.argv[1:]
    if "--db" in args:
        dbp = args[args.index("--db") + 1]
    os.makedirs(os.path.dirname(dbp), exist_ok=True)
    db = sqlite3.connect(dbp)
    ensure(db)
    generate(db)
    rows = db.execute(
        """SELECT id, title, bytes, count, confidence, reason, consequence, action
           FROM suggestions ORDER BY
             CASE confidence WHEN 'high' THEN 0 WHEN 'medium' THEN 1 ELSE 2 END,
             bytes DESC""").fetchall()
    if "--json" in args:
        print(json.dumps([{
            "id": r[0], "title": r[1], "bytes": r[2], "count": r[3],
            "confidence": r[4], "reason": r[5], "consequence": r[6], "action": r[7]
        } for r in rows], ensure_ascii=False, indent=2))
    else:
        for r in rows:
            print(f"[{r[4]:6}] {r[1]:<20} {human(r[2]):>9} ×{r[3]}")
            print(f"          {r[5]}")
            if r[7]:
                print(f"          → {r[7]}")

if __name__ == "__main__":
    main()
