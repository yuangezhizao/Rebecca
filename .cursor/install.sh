#!/usr/bin/env bash
# Rebecca 开发环境 install 脚本：幂等地准备工具链并构建/同步各子项目依赖。
# 由 .cursor/environment.json 的 install 调用；可重复运行。
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

# 1. Rust 工具链：hal/service 与 kava 使用 edition 2024，需要 rustc >= 1.85
log "Rust toolchain (stable, edition 2024 需要 >= 1.85)"
rustup update stable
rustup default stable
rustc --version

# 2. uv：所有 Python 子项目的包管理器
if ! command -v uv >/dev/null 2>&1; then
  log "安装 uv"
  curl -LsSf https://astral.sh/uv/install.sh | sh
fi
export PATH="$HOME/.local/bin:$PATH"
uv --version

# 3. 系统依赖
#    - protobuf-compiler: rebecca-hal CLI 的 build.rs 用 prost-build 需要 protoc
#    - libzmq3-dev:       screen/cover/lvgl 的 C++ 组件链接 libzmq（Rust 侧用纯 Rust zeromq crate，无需）
#    - libssl-dev/pkg-config: reqwest 的 native-tls
log "系统依赖 (apt)"
sudo apt-get update -qq
sudo apt-get install -y -qq \
  protobuf-compiler \
  libzmq3-dev \
  libssl-dev \
  pkg-config \
  build-essential

# 4. 构建 HAL 服务（主应用，支持 --mock-* 无硬件运行）
log "构建 hal/service (release)"
( cd hal/service && cargo build --release )

# 5. 生成 IMU proto 并构建 Rust CLI
#    rebecca-hal 的 build.rs 需要 src/imu_data.proto（被 gitignore），
#    其内容由 HAL 服务的 /imu0/schema 接口提供。这里临时起一个仅 mock-imu 的
#    实例拉取 schema，再构建 CLI。
PROTO="hal/cli-tool/rebecca-hal/src/imu_data.proto"
if [ ! -f "$PROTO" ]; then
  log "从临时 HAL 实例获取 IMU proto schema"
  ./hal/service/target/release/rebecca-hal-service --mock-imu --port 12599 >/tmp/rebecca-hal-proto.log 2>&1 &
  HAL_PID=$!
  fetched=""
  for _ in $(seq 1 30); do
    if curl -sf http://127.0.0.1:12599/imu0/schema -o "$PROTO"; then fetched=1; break; fi
    sleep 0.3
  done
  kill "$HAL_PID" 2>/dev/null || true
  wait "$HAL_PID" 2>/dev/null || true
  [ -n "$fetched" ] || { echo "获取 imu proto schema 失败"; cat /tmp/rebecca-hal-proto.log; exit 1; }
fi

log "构建 hal/cli-tool/rebecca-hal (release)"
( cd hal/cli-tool/rebecca-hal && cargo build --release )

log "构建 hal/cli-tool/kava (release)"
( cd hal/cli-tool/kava && cargo build --release )

# 6. Python 子项目依赖（uv）
for d in camera/camera screen/jerry-tv screen/cover/hotop_like hal/service/examples; do
  log "uv sync $d"
  ( cd "$d" && uv sync )
done

# 7. Next.js 副屏页面
log "npm install screen/cover/web/page"
( cd screen/cover/web/page && npm install )

log "install 完成 ✅"
echo "提示: screen/cover/web (canvas + puppeteer) 依赖较重的原生库与 Chromium，未纳入默认 install；"
echo "      如需可手动执行 'cd screen/cover/web && npm install'。"
