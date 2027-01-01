#!/bin/bash
set -euo pipefail

usage() {
    cat <<'HELP'
QaqeiboをReleaseビルドし、指定フォルダへ配置します。

使い方
  ./scripts/install.sh                  /Applicationsに配置
  ./scripts/install.sh ~/Applications  自分のApplicationsに配置
  ./scripts/install.sh --help          この説明を表示

配置済みのQaqeiboを終了してから実行してください。
ビルドログは ~/Library/Caches/Qaqeibo/install-build.log に保存します。
HELP
}

fail() {
    printf 'エラー: %s\n' "$*" >&2
    exit 1
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    --*) usage >&2; exit 1 ;;
esac
[[ $# -le 1 ]] || { usage >&2; exit 1; }
[[ "$(uname -s)" == Darwin ]] || fail "macOS上で実行してください。"
command -v xcodebuild >/dev/null || fail "Xcodeとコマンドラインツールをインストールしてください。"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd "$script_dir/.." && pwd)"
install_dir="${1:-/Applications}"
mkdir -p "$install_dir" || fail "配置先を作成できません。書き込み可能なフォルダを指定してください。"
install_dir="$(cd "$install_dir" && pwd -P)"
[[ -w "$install_dir" ]] || fail "配置先に書き込めません。例: ./scripts/install.sh ~/Applications"

installed_app="$install_dir/Qaqeibo.app"
cache_dir="$HOME/Library/Caches/Qaqeibo"
mkdir -p "$cache_dir"
lock_dir="$cache_dir/install.lock"
mkdir "$lock_dir" 2>/dev/null || fail "別の配置処理が実行中です。異常終了後の場合は、実行中の処理がないことを確認して $lock_dir を削除してください。"

stage_dir=""
cleanup() {
    local result=$?
    local preserve_stage=false
    trap - EXIT HUP INT TERM

    if [[ -n "$stage_dir" ]]; then
        if [[ $result -ne 0 && -e "$stage_dir/previous.app" ]]; then
            if [[ ! -e "$installed_app" && ! -L "$installed_app" ]]; then
                if ! /bin/mv "$stage_dir/previous.app" "$installed_app"; then
                    preserve_stage=true
                fi
            else
                preserve_stage=true
            fi
        fi
        if [[ "$preserve_stage" == true ]]; then
            printf '以前のアプリを保持しました: %s/previous.app\n' "$stage_dir" >&2
        else
            /bin/rm -rf "$stage_dir"
        fi
    fi
    /bin/rmdir "$lock_dir" || true
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' HUP TERM

# Build and stage the new bundle before moving the existing installation.
printf 'QaqeiboをReleaseビルドしています…\n'
build_log="$cache_dir/install-build.log"
if ! xcodebuild \
    -project "$project_root/Qaqeibo.xcodeproj" \
    -scheme Qaqeibo \
    -configuration Release \
    -destination "platform=macOS,arch=$(uname -m)" \
    -derivedDataPath "$cache_dir/DerivedData" \
    SWIFT_OPTIMIZATION_LEVEL=-O \
    build >"$build_log" 2>&1; then
    tail -n 50 "$build_log" >&2
    fail "ビルドに失敗しました。ログ: $build_log"
fi

built_app="$cache_dir/DerivedData/Build/Products/Release/Qaqeibo.app"
[[ -d "$built_app" ]] || fail "ビルド済みのQaqeibo.appが見つかりません。"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$built_app/Contents/Info.plist")"
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$built_app/Contents/Info.plist")"
[[ -n "$bundle_id" && -x "$built_app/Contents/MacOS/$executable" ]] || fail "ビルド結果が有効なアプリではありません。"

if [[ -e "$installed_app" || -L "$installed_app" ]]; then
    [[ -d "$installed_app" && ! -L "$installed_app" ]] || fail "配置先にアプリ以外のファイルまたはシンボリックリンクがあります: $installed_app"
    installed_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$installed_app/Contents/Info.plist")"
    [[ "$installed_id" == "$bundle_id" ]] || fail "配置先のアプリのBundle Identifierが異なります: $installed_id"
fi

check_running() {
    # Compare file identity so symlinked paths work and Xcode's separate build is excluded.
    local running_executable
    while IFS= read -r running_executable; do
        if [[ "$running_executable" -ef "$installed_app/Contents/MacOS/$executable" ]]; then
            fail "配置先のQaqeiboが起動中です。入力中の内容を保存してアプリを終了し、再実行してください。"
        fi
    done < <(/bin/ps -ww -axo comm=)
}
check_running

stage_dir="$(mktemp -d "$install_dir/.Qaqeibo-install.XXXXXX")"
/usr/bin/ditto "$built_app" "$stage_dir/Qaqeibo.app"
/usr/bin/codesign --verify --deep --strict "$stage_dir/Qaqeibo.app"
check_running

if [[ -e "$installed_app" ]]; then
    /bin/mv "$installed_app" "$stage_dir/previous.app"
fi
/bin/mv "$stage_dir/Qaqeibo.app" "$installed_app"

# Remove the cached build bundle so Spotlight/LaunchServices only sees the installed app.
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$lsregister" ]]; then
    "$lsregister" -u "$built_app" >/dev/null 2>&1 || true
    "$lsregister" -f "$installed_app" >/dev/null 2>&1 || true
fi
/bin/rm -rf "$built_app"

printf '配置完了: %s\n' "$installed_app"
printf 'FinderやSpotlightからQaqeiboを起動できます。\n'
