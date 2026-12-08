#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXEC_NAME="IBatYou"
DISPLAY_NAME="I bat you"
APP_BUNDLE="${ROOT_DIR}/build/${DISPLAY_NAME}.app"
RELEASE_DMG="${ROOT_DIR}/build/I-bat-you-macOS.dmg"
RELEASE_ZIP="${ROOT_DIR}/build/I-bat-you-macOS.zip"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "==> Building ${DISPLAY_NAME} (release)..."
cd "${ROOT_DIR}"

# When only Command Line Tools are installed on macOS 27+, MacOSX27.2.sdk expects Xcode's SwiftUIMacros plugin.
# Automatically fall back to MacOSX26.5.sdk if present and Xcode.app is not selected.
if [[ -z "${SDKROOT:-}" ]] && [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]]; then
  if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    echo "==> Using SDKROOT=${SDKROOT} (CommandLineTools compatibility)"
  fi
fi

SWIFT_FLAGS=()
if [[ "${IBATYOU_DISABLE_SANDBOX:-0}" == "1" ]]; then
  SWIFT_FLAGS+=(--disable-sandbox)
fi

swift build -c release ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"}

BIN_PATH="$(swift build -c release ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"} --show-bin-path)/${EXEC_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: Built binary not found at ${BIN_PATH}" >&2
  exit 1
fi

echo "==> Packaging ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}" "${ROOT_DIR}/build/IBatYou.app" "${RELEASE_DMG}" "${RELEASE_ZIP}" "${ROOT_DIR}/build/dmg-staging"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BIN_PATH}" "${MACOS_DIR}/${EXEC_NAME}"
chmod +x "${MACOS_DIR}/${EXEC_NAME}"

# Generate a crisp native macOS app icon (.icns) directly in Apple ICNS format.
# If Resources/AppIcon.png exists, masks it cleanly to the macOS squircle icon grid; otherwise falls back to vector symbol.
CUSTOM_ICON_PNG="${ROOT_DIR}/Resources/AppIcon.png"
swift - "${RESOURCES_DIR}/AppIcon.icns" "${CUSTOM_ICON_PNG}" <<'SWIFT'
import AppKit
import Foundation

let outIcnsPath = CommandLine.arguments[1]
let customIconPath = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""
let customSourceImage: NSImage? = (!customIconPath.isEmpty && FileManager.default.fileExists(atPath: customIconPath))
    ? NSImage(contentsOfFile: customIconPath)
    : nil

// Apple ICNS PNG-backed OSType chunks: (fourCC, pixelSize)
let entries: [(fourCC: String, px: Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024),
    ("ic11", 32),
    ("ic12", 64),
    ("ic13", 256),
    ("ic14", 512),
]

func renderIconPNG(px: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    let size = CGFloat(px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let inset = size * 0.08
    let bgRect = rect.insetBy(dx: inset, dy: inset)
    let radius = bgRect.width * 0.225
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: radius, yRadius: radius)

    if let custom = customSourceImage {
        bgPath.addClip()
        custom.draw(in: bgRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    } else {
        let gradient = NSGradient(
            starting: NSColor(calibratedRed: 1.0, green: 0.52, blue: 0.08, alpha: 1.0),
            ending: NSColor(calibratedRed: 0.88, green: 0.16, blue: 0.18, alpha: 1.0)
        )
        gradient?.draw(in: bgPath, angle: -45)

        if let symbol = NSImage(systemSymbolName: "bolt.shield.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size * 0.52, weight: .bold)) {
            let tinted = NSImage(size: symbol.size)
            tinted.lockFocus()
            NSColor.white.set()
            let symRect = NSRect(origin: .zero, size: symbol.size)
            symbol.draw(in: symRect)
            symRect.fill(using: .sourceAtop)
            tinted.unlockFocus()

            let drawRect = NSRect(
                x: (size - symbol.size.width) / 2.0,
                y: (size - symbol.size.height) / 2.0,
                width: symbol.size.width,
                height: symbol.size.height
            )
            tinted.draw(in: drawRect)
        }
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

var cache: [Int: Data] = [:]
var body = Data()

for entry in entries {
    let png = cache[entry.px] ?? renderIconPNG(px: entry.px)
    guard let png else { continue }
    cache[entry.px] = png

    body.append(contentsOf: entry.fourCC.utf8)
    var chunkLen = UInt32(png.count + 8).bigEndian
    withUnsafeBytes(of: &chunkLen) { body.append(contentsOf: $0) }
    body.append(png)
}

var icns = Data("icns".utf8)
var totalLen = UInt32(body.count + 8).bigEndian
withUnsafeBytes(of: &totalLen) { icns.append(contentsOf: $0) }
icns.append(body)

try icns.write(to: URL(fileURLWithPath: outIcnsPath))
SWIFT
rm -rf "${ROOT_DIR}/build/AppIcon.iconset"

cat > "${CONTENTS_DIR}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>ko</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>I bat you</string>
    <key>CFBundleExecutable</key>
    <string>IBatYou</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.ibatyou.battery-monitor</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>I bat you</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.3.6</string>
    <key>CFBundleVersion</key>
    <string>11</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true

echo "==> Creating macOS Disk Image (.dmg): ${RELEASE_DMG}..."
DMG_STAGE="${ROOT_DIR}/build/dmg-staging"
mkdir -p "${DMG_STAGE}"
cp -R "${APP_BUNDLE}" "${DMG_STAGE}/"
ln -s /Applications "${DMG_STAGE}/Applications"
if hdiutil create -volname "${DISPLAY_NAME}" -srcfolder "${DMG_STAGE}" -ov -format UDZO "${RELEASE_DMG}" >/dev/null 2>&1; then
  echo "==> Done! GitHub Release DMG: ${RELEASE_DMG}"
else
  echo "==> Notice: hdiutil blocked in sandbox; run ./scripts/build_app.sh in Terminal to create .dmg"
fi
rm -rf "${DMG_STAGE}"

ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${RELEASE_ZIP}"
echo "==> Done! App bundle: ${APP_BUNDLE}"
echo "==> Done! GitHub Release ZIP: ${RELEASE_ZIP}"
