#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""导出 B' 方案的模型资产：tone38 + acc_level 的 LightGBM（39 维）→ JSON。

口径与 analysis/ab_eval.py 完全一致：
  - 数据 corpus.jsonl + labeled/labels.json，剥离 suspect / 空文本
  - StratifiedKFold(5, shuffle, random_state=42)
  - LGBMClassifier(n_estimators=300, learning_rate=0.05, num_leaves=31,
                   class_weight='balanced', random_state=42,
                   deterministic=True, n_jobs=4)
  - 特征 = features.feature_names_for_groups(("text","bagu_text","context")) + acc_level
  - **不做标准化**（ab_eval 也不做），树阈值就是原始特征空间

产物（写入 $FISH_BASE/dist/，再拷进仓库 assets/fish/）：
  dist/fish_lgb.json           Dart 端推理用的紧凑树（并行数组）
  dist/bagu_wordlist.json      bagu 词表（原样拷贝）
  dist/golden.json             Dart ↔ Python 一致性验证用样本（含 38+1 维与 p_fish）
  analysis/l39_metrics.json    5 折 CV 指标（复核 0.8608）
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path

import numpy as np

BASE = Path(os.environ.get("FISH_BASE", "/opt/data/workspace/piliplus-feasibility"))
ML = Path(os.environ.get("FISH_ML_DIR", "/opt/data/workspace/bili/ml"))
sys.path.insert(0, str(ML))

import embed_train as ET  # noqa: E402
import features as F  # noqa: E402
import lightgbm as lgb  # noqa: E402
from sklearn.model_selection import StratifiedKFold  # noqa: E402

OUT = BASE / "dist"
OUT.mkdir(parents=True, exist_ok=True)

FEATURE_NAMES = F.feature_names_for_groups(("text", "bagu_text", "context")) + ["acc_level"]
assert len(FEATURE_NAMES) == 39, len(FEATURE_NAMES)

PARAMS = dict(
    n_estimators=300, learning_rate=0.05, num_leaves=31,
    class_weight="balanced", random_state=42, deterministic=True,
    verbose=-1, n_jobs=4,
)


def prf(y, pred):
    tp = int(((pred == 1) & (y == 1)).sum()); fp = int(((pred == 1) & (y == 0)).sum())
    fn = int(((pred == 0) & (y == 1)).sum())
    p = tp / (tp + fp) if tp + fp else 0.0
    r = tp / (tp + fn) if tp + fn else 0.0
    f = 2 * p * r / (p + r) if p + r else 0.0
    return dict(P=round(p, 4), R=round(r, 4), F1=round(f, 4), FP=fp,
                block_rate=round((tp + fp) / len(y), 4))


def vectorize(rows):
    cols = []
    for r in rows:
        feats = F.extract(r)
        cols.append([float(feats[n]) for n in FEATURE_NAMES])
    return np.asarray(cols, dtype=np.float64)


def dump_trees(booster) -> dict:
    dump = booster.dump_model()
    trees = []
    for info in dump["tree_info"]:
        st = info["tree_structure"]
        f_idx, thr, left, right, val = [], [], [], [], []

        def walk(node):
            i = len(f_idx)
            f_idx.append(-1); thr.append(0.0); left.append(0); right.append(0)
            val.append(float(node.get("leaf_value", 0.0)))
            if "split_index" in node:
                f_idx[i] = int(node["split_feature"])
                thr[i] = float(node["threshold"])
                dt = node.get("decision_type", "<=")
                if dt != "<=":
                    raise SystemExit(f"非数值分裂：{dt}")
                assert node.get("default_left", True) in (True, 1, "True"), "default_left 不是 True"
                li = walk(node["left_child"])
                ri = walk(node["right_child"])
                left[i], right[i] = li, ri
            return i

        walk(st)
        trees.append(dict(f=f_idx, t=thr, l=left, r=right, v=val))
    return trees


def predict_trees(trees, x, init_score):
    total = init_score
    for tr in trees:
        i = 0
        while tr["f"][i] >= 0:
            i = tr["l"][i] if x[tr["f"][i]] <= tr["t"][i] else tr["r"][i]
        total += tr["v"][i]
    return 1.0 / (1.0 + np.exp(-total))


def main():
    labels = ET.load_labels(ET.LABELS)
    rows, y, meta = ET.build_dataset(ET.load_corpus(ET.CORPUS), labels)
    print("数据：", {k: meta[k] for k in ("n_used", "n_fish", "n_human", "n_suspect_stripped")})
    X = vectorize(rows)
    print("X", X.shape, "finite", np.isfinite(X).all())
    for j, n in enumerate(FEATURE_NAMES):
        col = X[:, j]
        print(f"  {n:22s} min={col.min():10.4f} max={col.max():10.4f} "
              f"mean={col.mean():10.4f} nunique={len(np.unique(col))}")

    # ── 5 折 CV（复核 ab_eval 的 0.8608）──────────────────────────
    oof = np.zeros(len(y))
    skf = StratifiedKFold(5, shuffle=True, random_state=42)
    for k, (tr, te) in enumerate(skf.split(X, y)):
        m = lgb.LGBMClassifier(**PARAMS).fit(X[tr], y[tr])
        oof[te] = m.predict_proba(X[te])[:, 1]
        print(f"  fold{k}: n_te={len(te)} done")
    cv = prf(y, (oof >= 0.5).astype(int))
    cv["at090"] = prf(y, (oof >= 0.9).astype(int))
    cv["at095"] = prf(y, (oof >= 0.95).astype(int))
    print("CV:", cv)
    (BASE / "analysis" / "l39_metrics.json").write_text(
        json.dumps(dict(model="tone38+acc_level", cv=cv, params={
            k: v for k, v in PARAMS.items() if k != "verbose"}),
            ensure_ascii=False, indent=2), encoding="utf-8")

    # ── 全量重训 → 导出 ─────────────────────────────────────────
    final = lgb.LGBMClassifier(**PARAMS).fit(X, y)
    booster = final.booster_
    trees = dump_trees(booster)

    # 找 init_score：dump_model 不含它，用 raw sum 与 predict 的 logit 差反推
    raw = np.array([sum(_leaf(t, X[i]) for t in trees) for i in range(len(X))])
    p = booster.predict(X)
    logit = np.log(p / (1 - p))
    init = float(np.mean(logit - raw))
    spread = float(np.max(np.abs((logit - raw) - init)))
    print(f"init_score={init:.8f}  残差最大={spread:.2e}")
    assert spread < 1e-6, "init_score 不是常数，无法用单常数复现"

    pf = np.array([predict_trees(trees, X[i], init) for i in range(len(X))])
    print("纯树遍历 vs booster.predict：最大绝对差", float(np.max(np.abs(pf - p))))

    asset = dict(
        version="fish-tone38-acc-level@2026-12-10",
        objective="binary",
        n_features=39, n_trees=len(trees),
        feature_names=FEATURE_NAMES,
        init_score=init,
        trees=trees,
    )
    path = OUT / "fish_lgb.json"
    path.write_text(json.dumps(asset, ensure_ascii=False, separators=(",", ":")),
                    encoding="utf-8")
    print(f"模型资产：{path}  {path.stat().st_size/1024:.0f} KB  trees={len(trees)}")

    # ── 词表 ───────────────────────────────────────────────────
    wl = Path("/opt/data/workspace/feiyu-labor/wordlist.json")
    (OUT / "bagu_wordlist.json").write_text(wl.read_text(encoding="utf-8"), encoding="utf-8")
    print("词表：", (OUT / "bagu_wordlist.json").stat().st_size, "bytes")

    # ── golden：用于 Dart 端逐条对比 ───────────────────────────
    rng = np.random.default_rng(42)
    n_gold = min(200, len(rows))
    idx = np.sort(rng.choice(len(rows), size=n_gold, replace=False))
    gold = []
    for i in idx:
        r = rows[i]
        feats = F.extract(r)
        gold.append(dict(
            id=str(r.get("id")), text=r.get("text") or "", uname=r.get("uname") or "",
            level=int(r.get("level") or 0), is_reply=bool(r.get("isReply")),
            video_title=r.get("video_title") or "",
            parent_text=r.get("parent_text") or "",
            parent_uname=r.get("parent_uname") or "",
            label="fish" if y[i] == 1 else "human",
            features=[float(feats[n]) for n in FEATURE_NAMES],
            p_python=float(p[i]),
        ))
    gp = OUT / "golden.json"
    gp.write_text(json.dumps(dict(feature_names=FEATURE_NAMES, rows=gold),
                             ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(f"golden：{gp}  {gp.stat().st_size/1024:.0f} KB  rows={len(gold)}")

    # ── 全量 golden（1862 条，用于「零误差」回归）────────────────
    full = []
    for i, r in enumerate(rows):
        feats = F.extract(r)
        full.append(dict(
            id=str(r.get("id")), text=r.get("text") or "", uname=r.get("uname") or "",
            level=int(r.get("level") or 0),
            video_title=r.get("video_title") or "",
            parent_text=r.get("parent_text") or "",
            parent_uname=r.get("parent_uname") or "",
            label="fish" if y[i] == 1 else "human",
            features=[float(feats[n]) for n in FEATURE_NAMES],
            p_python=float(p[i]),
        ))
    fp = OUT / "golden_full.json"
    fp.write_text(json.dumps(dict(feature_names=FEATURE_NAMES, rows=full),
                             ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(f"golden_full：{fp}  {fp.stat().st_size/1024:.0f} KB  rows={len(full)}")


def _leaf(tr, x):
    i = 0
    while tr["f"][i] >= 0:
        i = tr["l"][i] if x[tr["f"][i]] <= tr["t"][i] else tr["r"][i]
    return tr["v"][i]


if __name__ == "__main__":
    main()
