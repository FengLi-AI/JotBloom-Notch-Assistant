#!/bin/bash
# A separate local app for design review. No installation, launch, or DMG.
set -euo pipefail
umask 022
export COPYFILE_DISABLE=1
root="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:?Usage: bash scripts/build-studio-preview.sh NEW_ABSOLUTE_OUTPUT_DIRECTORY}"
case "$output" in /*) ;; *) echo 'Pass a new absolute output directory.' >&2; exit 2 ;; esac
if [[ -e "$output" || -L "$output" ]]; then
    echo "Will not overwrite an existing path: $output" >&2
    exit 2
fi
id='com.jotbloom.mengsheng.studio2.polish'
title='萌生 2.0 精修版'
flags='$(inherited) JOTBLOOM_PREVIEW JOTBLOOM_POLISH'
if [[ "${JOTBLOOM_LAB:-0}" == 1 ]]; then
    id='com.jotbloom.mengsheng.studio2.lab'
    title='萌生 联动体验版'
    flags="$flags JOTBLOOM_LAB"
fi
work="$(mktemp -d /private/tmp/JotBloomStudio.XXXXXXXX)"
# Only the temporary products made by this invocation belong here. Keep
# failures for inspection, but don't leave multiple runnable preview copies
# with the same bundle identifier after a successful build.
project="$work/JotBloom.xcodeproj"
mkdir -p "$project/xcshareddata/xcschemes"
cp "$root/JotBloom.xcodeproj/xcshareddata/xcschemes/JotBloom.xcscheme" "$project/xcshareddata/xcschemes/"
# Scope the override to the app. The embedded framework keeps its own ID.
sed "s/PRODUCT_BUNDLE_IDENTIFIER = com\\.jotbloom\\.mengsheng;/PRODUCT_BUNDLE_IDENTIFIER = $id;/" \
    "$root/JotBloom.xcodeproj/project.pbxproj" > "$project/project.pbxproj"
[[ "$(grep -Fc "PRODUCT_BUNDLE_IDENTIFIER = $id;" "$project/project.pbxproj")" == 1 ]]
for directory in JotBloom JotBloomCore JotBloomTests; do
    ln -s "$root/$directory" "$work/$directory"
done

echo "Building local preview in $work"
xcodebuild -project "$project" -scheme JotBloom -configuration Release \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$work/build" \
    -disableAutomaticPackageResolution CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
    COMPILER_INDEX_STORE_ENABLE=NO ONLY_ACTIVE_ARCH=YES \
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$flags" build \
    > "$work/build.log" 2>&1 || { tail -35 "$work/build.log" >&2; exit 1; }

app="$work/build/Build/Products/Release/萌生｜JotBloom.app"
plist="$app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == "$id" ]]
python3 "$root/scripts/check-studio-identity.py" "$work/build/Build/Products/Release" "$id"
for info in "$plist" "$app/Contents/Resources/"*.lproj/InfoPlist.strings; do
    # The localizations can be OpenStep strings files, which plutil can
    # read but cannot update in-place without converting first.
    plutil -convert binary1 "$info"
    for name in CFBundleName CFBundleDisplayName; do
        plutil -replace "$name" -string "$title" "$info"
    done
done
xcrun swift -module-cache-path "$work/modules" "$root/scripts/render-studio-icon.swift" "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
mkdir -p "$(dirname "$output")"
mkdir "$output"
ditto --norsrc --noextattr "$app" "$output/$title.app"
codesign --verify --deep --strict "$output/$title.app"
# Remove only our disposable build tree. The three source directories
# inside it are symbolic links, never descend into their targets.
if [[ "$work" == /private/tmp/JotBloomStudio.???????? && ! -L "$work" && "$output" != "$work/"* ]]; then
    /bin/rm -rf -- "$work"
fi
echo "Preview ready: $output/$title.app"
echo "Isolated workspace: ~/Library/Application Support/$id"
