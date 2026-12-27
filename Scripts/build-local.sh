#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
project="$root/CodexMeter.xcodeproj/project.pbxproj"
build_dir="$root/build"
app="$build_dir/CodexMeter.app"

if [[ -z "${DEVELOPER_DIR:-}" && -d /Library/Developer/CommandLineTools ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi

printf "Checking macOS build tools…\n"
if ! sdk=$(/usr/bin/xcrun --sdk macosx --show-sdk-path 2>/dev/null) ||
   ! swiftc=$(/usr/bin/xcrun --sdk macosx --find swiftc 2>/dev/null); then
    echo "Install the macOS Command Line Tools with: xcode-select --install" >&2
    exit 1
fi

project_setting() {
    /usr/bin/awk -v key="$1" '
        match($0, key " = [^;]+;") {
            value = substr($0, RSTART, RLENGTH)
            sub(/^[^=]+ = /, "", value)
            sub(/;$/, "", value)
            print value
            exit
        }
    ' "$project"
}

minimum=$(project_setting MACOSX_DEPLOYMENT_TARGET)
version=$(project_setting MARKETING_VERSION)
build_number=$(project_setting CURRENT_PROJECT_VERSION)
identifier=$(project_setting PRODUCT_BUNDLE_IDENTIFIER)
if [[ ! "$minimum" =~ ^[0-9]+\.[0-9]+$ ||
      ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ||
      ! "$build_number" =~ ^[0-9]+$ ||
      ! "$identifier" =~ ^[A-Za-z0-9.-]+$ ]]; then
    echo "Could not read the app version and deployment settings from the Xcode project." >&2
    exit 1
fi

mkdir -p "$build_dir"
staging=$(mktemp -d "$build_dir/.codexmeter-build.XXXXXX")
compiler_pid=""
cleanup() {
    if [[ -n "$compiler_pid" ]] && kill -0 "$compiler_pid" 2>/dev/null; then
        kill "$compiler_pid" 2>/dev/null || true
    fi
    rm -rf -- "$staging"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
contents="$staging/CodexMeter.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"

printf 'Building CodexMeter %s for %s… The first build may take a minute.\n' "$version" "$(uname -m)"
compile=(
    "$swiftc" -swift-version 5 -parse-as-library -O -whole-module-optimization
    -sdk "$sdk" -target "$(uname -m)-apple-macosx$minimum"
    -module-cache-path "$build_dir/ModuleCache" -module-name CodexMeter
    "$root"/CodexMeter/*.swift "$root"/CodexMeter/Animations/*.swift
    -o "$contents/MacOS/CodexMeter"
)

if [[ -t 1 && "${TERM:-dumb}" != dumb ]]; then
    log="$staging/swiftc.log"
    "${compile[@]}" >"$log" 2>&1 &
    compiler_pid=$!
    frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    frame=0
    started=$SECONDS

    while kill -0 "$compiler_pid" 2>/dev/null; do
        printf '\r\033[K%s Compiling Swift… %ds' "${frames[frame]}" "$((SECONDS - started))"
        frame=$(((frame + 1) % ${#frames[@]}))
        sleep 0.1
    done

    result=0
    wait "$compiler_pid" || result=$?
    compiler_pid=""
    printf '\r\033[K'
    if [[ -s "$log" ]]; then
        cat "$log"
    fi
    if [[ "$result" -ne 0 ]]; then
        printf 'Build failed (Swift exited with status %d).\n' "$result" >&2
        exit "$result"
    fi
else
    "${compile[@]}"
fi

/bin/cp "$root/CodexMeter/Resources/AppIcon.icon/Assets/logo.png" "$contents/Resources/logo.png"
# Use the exported Icon Composer icon for builds with only Command Line Tools.
/bin/cp "$root/CodexMeter/Resources/AppIcon.icns" "$contents/Resources/AppIcon.icns"

cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>CodexMeter</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon.icns</string>
	<key>CFBundleIdentifier</key>
	<string>$identifier</string>
	<key>CFBundleName</key>
	<string>CodexMeter</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$version</string>
	<key>CFBundleVersion</key>
	<string>$build_number</string>
	<key>LSMinimumSystemVersion</key>
	<string>$minimum</string>
	<key>LSUIElement</key>
	<true/>
</dict>
</plist>
PLIST

printf "Signing the app for local use…\n"
/usr/bin/codesign --force --sign - "$staging/CodexMeter.app"
if [[ -e "$app" || -L "$app" ]]; then
    mv "$app" "$staging/previous.app"
fi
mv "$staging/CodexMeter.app" "$app"
printf 'Build complete: %s\n' "$app"
printf 'To launch: open "%s"\n' "$app"

if [[ -t 0 ]]; then
    printf 'Press any key to open the build folder in Finder, or Esc to skip. '
    if IFS= read -r -s -n 1 key && [[ "$key" != $'\e' ]]; then
        /usr/bin/open "$build_dir" </dev/null >/dev/null 2>&1 &
    fi
    printf '\n'
fi
