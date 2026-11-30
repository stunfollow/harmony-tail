#!/usr/bin/env bash
# 可复现构建脚本：从固定 commit 的上游源码，构建 libtailscale.so 与未签名 HAP。
#
# 用法：
#   ./build.sh            # 全流程
#   ./build.sh native     # 只构建 libtailscale.so
#   ./build.sh hap        # 只构建 HAP（需先有 libtailscale.so）
#
# 依赖：macOS arm64、curl、tar、shasum、Node（系统版本，非命令行工具自带的那个）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CLI_TOOLS="${CLI_TOOLS:-$HOME/command-line-tools}"
MIRROR="${GITHUB_MIRROR:-https://gh-proxy.com/https://github.com}"
TP="$ROOT/third_party"
DL="$TP/_dl"

# 固定版本（AUDIT.md 中逐条记录）
GO_OHOS_COMMIT="8ceecb00c2fd8450e01284237c660f492e9c7542"   # tag go1.27.3-ohos.1
TAILSCALE_OH_COMMIT="40a8ac55b87a10070ea76d0cf298449db67b8b63"
OHOS_NAPI_COMMIT="53712182b2b4589f70bf4c9073772ea7f260615f"
LIBTAILSCALE_COMMIT="dacde75057ff350e146505829beff446e6823966"
TAILSCALE_COMMIT="503010831ecd44ab3d86864e5e65ff9f8b969d88"

# 下载件 sha256（与 AUDIT.md 一致）
SHA_GO_OHOS_SRC="5862f2b9db89100c2b20cd61c147c82a5244c7908d31aa89085efae19a487220"
SHA_GO_OHOS_BIN="c723ba8663883b6711e79035ca79e5a244297539d33848afa4e13a9a0c86fd1b"
SHA_TAILSCALE_OH="7f22d006df51b1cc82b03a17a931a46c2005db031d1b53c90b7128ee12d434c4"
SHA_OHOS_NAPI="6e4917032672723129a81955f6bb30199ec91f4aaf43825da1745d53019d9fa4"
SHA_LIBTAILSCALE="d1f63819f16818c53c8e6be6e33a976ef977a9a492bc3d6723321beb5c11ad12"
SHA_TAILSCALE="4a958a6235549dc0792d321486ddb704d258fb2fd72f9aeefa34121e844035e0"
SHA_JDK="78b08c7f5a0598242d5719c022e19479cb4a3aa45c37c19726a757a469ed1c15"

log() { printf '\n=== %s ===\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# fetch <url> <out> <sha256>
fetch() {
  local url="$1" out="$2" want="$3"
  if [[ -f "$out" ]] && [[ "$(shasum -a 256 "$out" | cut -d' ' -f1)" == "$want" ]]; then
    echo "cached  $(basename "$out")"
    return 0
  fi
  mkdir -p "$(dirname "$out")"
  echo "get     $url"
  curl -fL --retry 3 --retry-delay 2 -m 1800 -o "$out" "$url"
  local got; got="$(shasum -a 256 "$out" | cut -d' ' -f1)"
  [[ "$got" == "$want" ]] || die "sha256 不匹配: $out 期望 $want 实际 $got"
  echo "verified $(basename "$out")"
}

# unpack <tarball> <dir>
unpack() {
  local tgz="$1" dir="$2"
  rm -rf "$dir"; mkdir -p "$dir"
  tar -xzf "$tgz" -C "$dir" --strip-components=1
  echo "unpacked $(basename "$dir")"
}

check_tools() {
  log "检查工具链"
  [[ -d "$CLI_TOOLS/sdk/default/openharmony" ]] || die "缺少鸿蒙 SDK：$CLI_TOOLS/sdk/default/openharmony"
  [[ -x "$CLI_TOOLS/hvigor/bin/hvigorw" ]] || die "缺少 hvigor：$CLI_TOOLS/hvigor/bin/hvigorw"
  [[ -n "${JAVA_HOME:-}" && -x "${JAVA_HOME}/bin/java" ]] || die "未设置 JAVA_HOME（打包 HAP 需要 JDK 17）"
  command -v node >/dev/null || die "找不到 node"
  # 命令行工具自带的 node 在本机会挂起，优先用系统 node
  "$(command -v node)" -v
  "$JAVA_HOME/bin/java" -version 2>&1 | head -1
}

setup_sdk_shim() {
  # hvigor 6.x 期望 SDK 布局为 sdk/<version>/{ets,js,native,...}；
  # 命令行工具自带的是 sdk/default/openharmony/...，这里在工作区内建镜像，不改动原目录。
  log "准备 SDK 目录镜像"
  local shim="$ROOT/tools/sdk/26.0.0"
  local src="$CLI_TOOLS/sdk/default/openharmony"
  mkdir -p "$shim"
  for d in ets js native previewer toolchains; do
    ln -sfn "$src/$d" "$shim/$d"
  done
  if [[ ! -f "$shim/oh-uni-package.json" ]]; then
    cat > "$shim/oh-uni-package.json" <<'EOF'
{
  "apiVersion": "26",
  "displayName": "OpenHarmony SDK",
  "meta": { "metaVersion": "3.0.2" },
  "path": "",
  "platformVersion": "26.0.0",
  "releaseType": "Release",
  "version": "26.0.0.105"
}
EOF
  fi
  export OHOS_BASE_SDK_HOME="$ROOT/tools/sdk"
  export DEVECO_SDK_HOME="$CLI_TOOLS/sdk"
  export DEVECO_NODE_HOME="$(dirname "$(dirname "$(command -v node)")")"
}

build_native() {
  log "下载并固定上游源码"
  fetch "$MIRROR/Xinlong-Wu/go-ohos/archive/$GO_OHOS_COMMIT.tar.gz" "$DL/go-ohos.tar.gz" "$SHA_GO_OHOS_SRC"
  fetch "$MIRROR/Xinlong-Wu/tailscale-oh/archive/$TAILSCALE_OH_COMMIT.tar.gz" "$DL/tailscale-oh.tar.gz" "$SHA_TAILSCALE_OH"
  fetch "$MIRROR/Xinlong-Wu/ohos-napi/archive/$OHOS_NAPI_COMMIT.tar.gz" "$DL/ohos-napi.tar.gz" "$SHA_OHOS_NAPI"
  fetch "$MIRROR/tailscale/libtailscale/archive/$LIBTAILSCALE_COMMIT.tar.gz" "$DL/libtailscale.tar.gz" "$SHA_LIBTAILSCALE"
  fetch "$MIRROR/tailscale/tailscale/archive/$TAILSCALE_COMMIT.tar.gz" "$DL/tailscale.tar.gz" "$SHA_TAILSCALE"

  log "准备 go-ohos 工具链"
  fetch "$MIRROR/Xinlong-Wu/go-ohos/releases/download/go1.27.3-ohos.1/go1.27.3-ohos.1-darwin-arm64.tar.gz" \
        "$ROOT/tools/go-ohos-darwin-arm64.tar.gz" "$SHA_GO_OHOS_BIN"
  local goroot="$ROOT/tools/go-ohos/go1.27.3-ohos.1"
  if [[ ! -x "$goroot/bin/go" ]]; then
    mkdir -p "$ROOT/tools/go-ohos"
    tar -xzf "$ROOT/tools/go-ohos-darwin-arm64.tar.gz" -C "$ROOT/tools/go-ohos"
  fi
  "$goroot/bin/go" version

  log "解压上游源码"
  [[ -d "$TP/go-ohos" ]]     || unpack "$DL/go-ohos.tar.gz" "$TP/go-ohos"
  [[ -d "$TP/tailscale-oh" ]] || unpack "$DL/tailscale-oh.tar.gz" "$TP/tailscale-oh"
  [[ -d "$TP/ohos-napi" ]]    || unpack "$DL/ohos-napi.tar.gz" "$TP/ohos-napi"
  [[ -d "$TP/libtailscale" ]] || unpack "$DL/libtailscale.tar.gz" "$TP/libtailscale"

  log "同步适配层代码"
  local ON="$ROOT/src/app"
  cp "$TP/libtailscale/tailscale.go" \
     "$TP/libtailscale/fd_linux.go" \
     "$TP/libtailscale/fd_other.go" \
     "$TP/libtailscale/tailscale.c" \
     "$TP/libtailscale/tailscale.h" "$ON"/
  # 把 libtailscale 的 import 指向 tailscale-oh 的 module 路径
  sed -i '' 's#tailscale\.com/#github.com/Xinlong-Wu/tailscale-oh/#g' "$ON"/tailscale.go

  log "交叉编译 libtailscale.so"
  local ndk="$CLI_TOOLS/sdk/default/openharmony/native"
  export PATH="$goroot/bin:$PATH"
  export GOPROXY="${GOPROXY:-https://goproxy.cn,direct}"
  export GOSUMDB=off
  export CC="$ndk/llvm/bin/aarch64-unknown-linux-ohos-clang"
  export CXX="$ndk/llvm/bin/aarch64-unknown-linux-ohos-clang++"
  export CGO_CFLAGS="--target=aarch64-linux-ohos --sysroot=$ndk/sysroot -D__MUSL__"
export CGO_LDFLAGS="--target=aarch64-linux-ohos --sysroot=$ndk/sysroot -L$ndk/sysroot/usr/lib/aarch64-linux-ohos"
  ( cd "$ON" && CGO_ENABLED=1 GOOS=openharmony GOARCH=arm64 \
      go build -tlsmodegd -buildmode=c-shared -o libtailscale.so . )
  file "$ON/libtailscale.so"
  echo "$ON/libtailscale.so"
}

build_hap() {
  log "构建未签名 HAP"
  local proj="$ROOT/src/harmony"
  [[ -f "$ROOT/src/app/libtailscale.so" ]] || die "缺少 libtailscale.so，请先运行 ./build.sh native"
  mkdir -p "$proj/entry/libs/arm64-v8a"
  cp "$ROOT/src/app/libtailscale.so" "$proj/entry/libs/arm64-v8a/"
  ( cd "$proj" && "$CLI_TOOLS/bin/hvigorw" --no-daemon assembleHap \
      --mode module -p product=default -p module=entry@default )
  local hap="$proj/entry/build/default/outputs/default/entry-default-unsigned.hap"
  [[ -f "$hap" ]] || die "HAP 未生成"
  mkdir -p "$ROOT/publish"
  cp "$hap" "$ROOT/publish/harmony-tailscale-unsigned.hap"
  echo "HAP: $ROOT/publish/harmony-tailscale-unsigned.hap"
}

main() {
  local mode="${1:-all}"
  check_tools
  setup_sdk_shim
  case "$mode" in
    native) build_native ;;
    hap)    build_hap ;;
    all)    build_native; build_hap ;;
    *)      die "未知参数：$mode（可选 all|native|hap）" ;;
  esac
  log "完成"
  shasum -a 256 "$ROOT/publish/"* 2>/dev/null || true
}

main "$@"
