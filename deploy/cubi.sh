#!/usr/bin/env bash
# 個人網頁在 Cubi N9（家用伺服器）上的部署
#
# 用法：deploy/cubi.sh [prod|staging] [git ref，預設 origin/main]
#   prod     → https://me.chlinandy.com（經 Cloudflare Tunnel 公開）
#   staging  → https://me.home.chlinandy.com（只在 tailnet，給審稿用）
#
# 流程：git fetch → git archive 指定版本到暫存目錄 → node 容器 npm ci + build
#       → 複製 dist 到 ~/sites/.releases/me/<sha> → 原子切換 ~/sites/me/{prod,staging}（相對 symlink）。
# 成品由 homelab 的 Caddy 提供（/srv/sites/me/...，規則照 homelab README「接入應用」第 2 條）。
# 保留最近 KEEP 份 release；prod／staging 正在用的不刪。
set -euo pipefail
TARGET=${1:-prod}; REF=${2:-origin/main}
case "$TARGET" in prod|staging) ;; *) echo "第一個參數只能是 prod 或 staging" >&2; exit 2;; esac
SRC=$(cd "$(dirname "$0")/.." && pwd)          # 這個 repo 的 clone（~/services/personal-page）
SITES=$HOME/sites; NAME=me
REL_DIR=$SITES/.releases/$NAME
NODE_IMAGE=node:22.23.5-bookworm-slim            # 與 CI（node 22）一致
KEEP=${KEEP:-3}

mkdir -p "$REL_DIR" "$SITES/$NAME"
exec 9>"$SRC/.deploy.lock"; flock -n 9 || { echo "已有部署在進行" >&2; exit 1; }
log() { printf '[%s] %s\n' "$(date +%T)" "$*"; }

git -C "$SRC" fetch -q origin
SHA=$(git -C "$SRC" rev-parse --short=12 "$REF^{commit}")
REL="$REL_DIR/$SHA"
log "版本 $SHA（$(git -C "$SRC" log -1 --format=%s "$SHA" | cut -c1-60)）"

if [ ! -f "$REL/index.html" ]; then
  W=$(mktemp -d /tmp/personal-page-build.XXXXXX)
  trap 'rm -rf -- "${W:?}"' EXIT
  git -C "$SRC" archive "$SHA" | tar -x -C "$W"
  log "建置（$NODE_IMAGE）"
  # EmailJS 三個值未設定 → 聯絡表單不顯示，只顯示 Email
  docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e CI=1 -v "$W:/w" -w /w "$NODE_IMAGE" \
    sh -c 'npm ci --no-audit --no-fund --loglevel=error && npm run build' | tail -3
  test -f "$W/dist/index.html"
  mkdir -p "$REL.tmp" && cp -a "$W/dist/." "$REL.tmp/" && mv -T "$REL.tmp" "$REL"
  chmod -R a+rX "$REL"
else
  log "此版本已建置過，直接切換"
fi

# ~/sites/me/<target> → ../.releases/me/<sha>（相對路徑，容器內的 /srv/sites 也解析得到）
ln -sfn "../.releases/$NAME/$SHA" "$SITES/$NAME/$TARGET.new" && mv -T "$SITES/$NAME/$TARGET.new" "$SITES/$NAME/$TARGET"
log "$TARGET → $SHA（$(du -sh "$REL" | cut -f1)）"

IN_USE=$(for t in prod staging; do readlink "$SITES/$NAME/$t" 2>/dev/null | xargs -r basename; done)
ls -1t "$REL_DIR" | tail -n +"$((KEEP + 1))" | while read -r old; do
  grep -qx "$old" <<< "$IN_USE" && continue
  log "刪除舊版本 $old"; rm -rf -- "${REL_DIR:?}/${old:?}"
done
