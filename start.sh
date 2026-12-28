#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
PORT="${PORT:-3000}"
OUTPUT_DIR="$PROJECT_DIR/dist"
METADATA_FILE="/home/runner/work/_temp/omgithub-web/deployment-output.json"

run() { /usr/bin/time -p "$@"; }
fail() { printf 'start.sh: %s\n' "$*" >&2; exit 1; }

[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT >= 1 && PORT <= 65535 )) || fail "PORT must be between 1 and 65535 (got '$PORT')."

if [[ -f "$PROJECT_DIR/package.json" ]]; then
  if [[ ! -d "$PROJECT_DIR/node_modules" ]]; then
    if [[ -f "$PROJECT_DIR/package-lock.json" ]]; then
      run npm ci --no-audit --no-fund
    else
      run npm install --no-audit --no-fund
    fi
  fi
  HAS_BUILD="$(run node -e 'const p=require(process.argv[1]); process.stdout.write(p.scripts?.build ? "yes" : "no")' "$PROJECT_DIR/package.json")"
  if [[ "$HAS_BUILD" == yes ]]; then
    run npm run build
  fi
fi

if [[ ! -f "$OUTPUT_DIR/index.html" ]]; then
  if [[ -f "$PROJECT_DIR/index.html" ]]; then
    run mkdir -p "$OUTPUT_DIR"
    run python3 - "$PROJECT_DIR" "$OUTPUT_DIR" <<'PY'
import os, shutil, sys
source, destination = map(os.path.abspath, sys.argv[1:])
for name in os.listdir(source):
    if name in {"dist", "node_modules", ".git", ".agents", ".omgithub", ".github"}:
        continue
    origin = os.path.join(source, name)
    target = os.path.join(destination, name)
    if os.path.isdir(origin):
        shutil.copytree(origin, target, dirs_exist_ok=True)
    elif os.path.isfile(origin):
        shutil.copy2(origin, target)
PY
  elif [[ -f "$PROJECT_DIR/build/index.html" ]]; then
    run mkdir -p "$OUTPUT_DIR"
    run cp -a "$PROJECT_DIR/build/." "$OUTPUT_DIR/"
  else
    run mkdir -p "$OUTPUT_DIR"
    run node --input-type=module - "$OUTPUT_DIR/index.html" <<'NODE'
import { writeFileSync } from 'node:fs'
const output = process.argv[2]
const html = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="theme-color" content="#090b19"><title>Grand Chaos Miami · Build Status</title>
<style>
*{box-sizing:border-box}html,body{margin:0;min-height:100%;font-family:Inter,ui-sans-serif,system-ui,-apple-system,"Segoe UI",sans-serif;color:#f3f5ff}body{min-height:100vh;overflow-x:hidden;background:radial-gradient(ellipse at 72% 10%,#39205a 0,transparent 38%),radial-gradient(ellipse at 15% 80%,#102f42 0,transparent 42%),#090b19}.scene{min-height:100vh;display:grid;place-items:center;padding:32px 20px;position:relative;isolation:isolate}.scene:before{content:"";position:absolute;inset:0;z-index:-1;opacity:.18;background-image:linear-gradient(#4bd5fa33 1px,transparent 1px),linear-gradient(90deg,#4bd5fa33 1px,transparent 1px);background-size:48px 48px;mask-image:linear-gradient(transparent,#000 45%,#000)}.card{width:min(760px,100%);padding:clamp(26px,6vw,58px);border:1px solid #a4b6ff38;border-radius:28px;background:#101326dc;box-shadow:0 28px 100px #0008,0 0 80px #f14ca71c;backdrop-filter:blur(16px)}.eyebrow{color:#62e3ed;font-size:12px;font-weight:800;letter-spacing:.22em;text-transform:uppercase}.title{margin:18px 0 10px;font-size:clamp(38px,8vw,76px);line-height:.94;letter-spacing:-.065em}.title span{display:block;color:#fb5cac;text-shadow:0 0 36px #fb5cac55}.sub{color:#b6bfd7;font-size:16px;line-height:1.65;max-width:570px}.status{margin-top:30px;padding:18px 20px;border-radius:16px;border:1px solid #f2b34a55;background:#f2b34a0e}.status strong{display:block;color:#ffd278;font-size:14px;margin-bottom:6px}.status p{margin:0;color:#d4d8e7;font-size:14px;line-height:1.6}.meta{display:flex;flex-wrap:wrap;gap:10px;margin-top:24px}.pill{padding:8px 12px;border-radius:99px;background:#ffffff0b;border:1px solid #ffffff16;color:#aeb8d3;font-size:11px;letter-spacing:.08em;text-transform:uppercase}.pill b{color:#75f0cb;margin-right:7px}.horizon{position:absolute;bottom:0;width:100%;height:20vh;z-index:-1;background:linear-gradient(transparent,#f14ca70c)}
</style></head><body><main class="scene"><div class="horizon"></div><article class="card"><div class="eyebrow">Miami · 1986 · Build check</div><h1 class="title">GRAND CHAOS <span>MIAMI</span></h1><p class="sub">The static preview server is online and serving the project build directory.</p><section class="status" role="status"><strong>Game source not found</strong><p>No application entry point or package build was present in the project when this deployment was prepared. Add the game source and rebuild to replace this setup status page with the playable game.</p></section><div class="meta"><span class="pill"><b>●</b>Web server ready</span><span class="pill">Port 3000</span><span class="pill">Static output · dist/</span></div></article></main></body></html>`
writeFileSync(output, html)
NODE
  fi
fi

[[ -f "$OUTPUT_DIR/index.html" ]] || fail "build did not produce $OUTPUT_DIR/index.html"
run mkdir -p "$(dirname "$METADATA_FILE")"
run node --input-type=module - "$PROJECT_DIR" "$OUTPUT_DIR" "$METADATA_FILE" <<'NODE'
import { writeFileSync } from 'node:fs'
import { resolve } from 'node:path'
const [project, directory, file] = process.argv.slice(2)
writeFileSync(file, JSON.stringify({ project: resolve(project), directory: resolve(directory) }) + '\n')
NODE
printf 'Serving %s on 0.0.0.0:%s\n' "$OUTPUT_DIR" "$PORT"
exec /usr/bin/time -p python3 -m http.server "$PORT" --bind 0.0.0.0 --directory "$OUTPUT_DIR"
