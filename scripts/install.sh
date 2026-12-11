#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="AgyStatus"
APP_BUNDLE="${HOME}/Applications/${APP_NAME}.app"
HOOK_DEST="${HOME}/.local/bin/agy-status-hook"
HOOKS_JSON="${HOME}/.gemini/config/hooks.json"

echo "==> Building release binaries..."
cd "$ROOT_DIR"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
HUD_BIN="${BIN_DIR}/${APP_NAME}"
HOOK_BIN="${BIN_DIR}/agy-status-hook"

echo "==> Installing hook binary to ${HOOK_DEST}..."
mkdir -p "$(dirname "$HOOK_DEST")"
cp -f "$HOOK_BIN" "$HOOK_DEST"
chmod +x "$HOOK_DEST"

echo "==> Packaging macOS app bundle at ${APP_BUNDLE}..."
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
cp -f "$HUD_BIN" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

cat > "${APP_BUNDLE}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>AgyStatus</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.sparrownet.agy-status</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AgyStatus</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>AgyStatus uses Apple Events to focus the matching iTerm2 tab and pane when you click a session.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "==> Configuring Antigravity global hooks in ${HOOKS_JSON}..."
mkdir -p "$(dirname "$HOOKS_JSON")"
python3 - "$HOOKS_JSON" "$HOOK_DEST" <<'PY'
import json, os, sys, tempfile

hooks_path, hook_bin = sys.argv[1], sys.argv[2]
data = {}
if os.path.exists(hooks_path):
    try:
        with open(hooks_path, "r", encoding="utf-8") as f:
            raw = f.read().strip()
            if raw:
                data = json.loads(raw)
    except Exception as e:
        print(f"Warning: could not parse existing {hooks_path}: {e}", file=sys.stderr)
        sys.exit(1)

handler = {
    "type": "command",
    "command": hook_bin,
    "timeout": 5,
}

data["agy-status"] = {
    "enabled": True,
    "SessionStart": [handler],
    "PreInvocation": [handler],
    "PostToolUse": [
        {
            "matcher": "*",
            "hooks": [handler],
        }
    ],
    "Stop": [handler],
}

hooks_dir = os.path.dirname(hooks_path)
fd, tmp_path = tempfile.mkstemp(prefix=".hooks.", suffix=".tmp", dir=hooks_dir)
try:
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp_path, hooks_path)
except Exception:
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    raise
print(f"Updated {hooks_path}")
PY

echo "==> Done!"
echo "Launch HUD:   open \"${APP_BUNDLE}\""
echo "Hook binary:  ${HOOK_DEST}"
