#!/bin/zsh
set -euo pipefail

[[ $# -eq 1 ]] || { echo "用法: embed-tools.sh <目标 Tools 目录>" >&2; exit 2; }

TOOLS_DIR="$1"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR_DIR="$ROOT_DIR/Vendor/macos13-universal"
BIN_DIR="$TOOLS_DIR/bin"
LIB_DIR="$TOOLS_DIR/lib"
LICENSE_DIR="$TOOLS_DIR/licenses"
rm -rf "$TOOLS_DIR"
mkdir -p "$BIN_DIR" "$LIB_DIR" "$LICENSE_DIR"

locate_tool() {
    local name="$1"
    local tool="$VENDOR_DIR/bin/$name"
    [[ -x "$tool" ]] || return 1
    echo "$tool"
}

for name in adb idevice_id ideviceinstaller; do
    source_path="$(locate_tool "$name" || true)"
    [[ -n "$source_path" ]] || {
        echo "Vendor 中缺少 $name，无法创建可复现的应用包。" >&2
        echo "请恢复 Vendor/macos13-universal，或按 README 的说明重建工具。" >&2
        exit 1
    }
    cp -L "$source_path" "$BIN_DIR/$name"
    chmod 755 "$BIN_DIR/$name"
done

for bundled_tool in adb idevice_id ideviceinstaller; do
    architectures="$(lipo -archs "$BIN_DIR/$bundled_tool")"
    [[ "$architectures" == *arm64* && "$architectures" == *x86_64* ]] || {
        echo "$bundled_tool 不是 Universal 2: $architectures" >&2
        exit 1
    }
done

# hdc 为可选内嵌工具：允许单架构（如仅 arm64），不伪造架构；缺失时不阻塞构建。
HDC_BUNDLED=0
hdc_source="$(locate_tool "hdc" || true)"
if [[ -n "$hdc_source" ]]; then
    cp -L "$hdc_source" "$BIN_DIR/hdc"
    chmod 755 "$BIN_DIR/hdc"
    hdc_archs="$(lipo -archs "$BIN_DIR/hdc" 2>/dev/null || echo "unknown")"
    if [[ "$hdc_archs" == *arm64* && "$hdc_archs" == *x86_64* ]]; then
        echo "已嵌入 hdc（Universal 2: $hdc_archs）"
    else
        echo "已嵌入 hdc（单架构: $hdc_archs，允许非 Universal 2）"
    fi
    HDC_BUNDLED=1
else
    echo "提示：未在 $VENDOR_DIR/bin/hdc 找到 hdc，跳过内嵌（运行时将自动查找本机 DevEco Studio / OpenHarmony SDK 或 PATH 中的 hdc）。"
fi

for ios_tool in idevice_id ideviceinstaller; do
    minos="$(vtool -show-build "$BIN_DIR/$ios_tool" | awk '/minos/{print $2}' | sort -Vu)"
    [[ "$minos" == "13.0" ]] || {
        echo "$ios_tool 的最低系统版本是 $minos，不是 13.0。" >&2
        echo "请先运行 ./scripts/build-ios-tools-universal.sh" >&2
        exit 1
    }
done

# 递归复制非系统动态库（含 Homebrew iOS 工具及 hdc 可能依赖的库），并改成 App 内相对路径。
queue=("$BIN_DIR/idevice_id" "$BIN_DIR/ideviceinstaller")
if [[ "$HDC_BUNDLED" -eq 1 ]]; then
    queue+=("$BIN_DIR/hdc")
fi
index=1
while (( index <= ${#queue[@]} )); do
    target="${queue[$index]}"
    (( index += 1 ))
    dependencies=("${(@f)$(otool -L "$target" | awk '/^\t/ { sub(/^\t/, ""); sub(/ \(compatibility version .*/, ""); print }' | sort -u | grep -vE '^(/System/|/usr/lib/|@loader_path/|@executable_path/)' || true)}")
    for dependency in "${dependencies[@]}"; do
        [[ -n "$dependency" ]] || continue
        filename="${dependency:t}"
        source_dep="$dependency"
        if [[ "$dependency" == @rpath/* ]]; then
            # 若为 @rpath 依赖，尝试从 Vendor/lib 或工具同级目录查找
            for candidate in "$VENDOR_DIR/lib/$filename" "${hdc_source:h}/$filename" "${hdc_source:h}/../lib/$filename"; do
                if [[ -f "$candidate" ]]; then
                    source_dep="$candidate"
                    break
                fi
            done
        fi
        [[ -f "$source_dep" ]] || {
            echo "警告：跳过无法解析的动态库依赖 $dependency（来源：${target:t}）" >&2
            continue
        }
        destination="$LIB_DIR/$filename"
        if [[ ! -f "$destination" ]]; then
            cp -L "$source_dep" "$destination"
            chmod 755 "$destination"
            queue+=("$destination")
        fi
        if [[ "$target" == "$BIN_DIR/"* ]]; then
            replacement="@loader_path/../lib/$filename"
        else
            replacement="@loader_path/$filename"
        fi
        install_name_tool -change "$dependency" "$replacement" "$target"
    done
done

for library in "$LIB_DIR"/*.dylib(N); do
    install_name_tool -id "@loader_path/${library:t}" "$library"
done

# 将所有实际或间接依赖的许可证随 App 一起交付；不依赖网络下载。
if [[ -d "$VENDOR_DIR/licenses" ]]; then
    cp "$VENDOR_DIR/licenses/"* "$LICENSE_DIR/"
fi
for formula in libimobiledevice ideviceinstaller libplist libimobiledevice-glue libusbmuxd libzip openssl@3 xz zstd; do
    prefix="$(brew --prefix "$formula" 2>/dev/null || true)"
    [[ -n "$prefix" ]] || continue
    for license in "$prefix"/COPYING*(N) "$prefix"/LICENSE*(N); do
        cp "$license" "$LICENSE_DIR/${formula//\@/-}-${license:t}"
    done
done

cat > "$LICENSE_DIR/README.txt" <<'EOF'
App Installer bundles Android SDK Platform-Tools (adb) and components from the
libimobiledevice ecosystem. See the accompanying notice/license files. The
corresponding upstream projects and source code are available from:

https://developer.android.com/tools/releases/platform-tools
https://github.com/libimobiledevice/libimobiledevice
https://github.com/libimobiledevice/ideviceinstaller

Additional dynamically linked libraries retain their respective licenses.
Run `otool -L` on Tools/lib files to audit the packaged dependency set.
EOF

echo "已嵌入工具：$(du -sh "$TOOLS_DIR" | awk '{print $1}')"
