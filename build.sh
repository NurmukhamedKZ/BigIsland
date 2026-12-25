#!/bin/zsh
# Собирает build/BigIsland.app, ставит в /Applications и запускает оттуда: ./build.sh
# Всегда ставим в /Applications: автозапуск смотрит туда, и копия не должна устаревать.
set -e
cd "$(dirname "$0")"

# В Command Line Tools 27 нет плагина SwiftUIMacros, а в SDK 27 @State — макрос: собираем против SDK 26, пока он установлен.
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
if [[ -d $SDK ]]; then swift build -c release --sdk $SDK; else swift build -c release; fi

APP=build/BigIsland.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/BigIsland "$APP/Contents/MacOS/"
# Шрифты формул SwiftMath: Bundle.module ищет их в Contents/Resources, без них чат падает на первой формуле.
mkdir -p "$APP/Contents/Resources"
cp -R .build/release/SwiftMath_SwiftMath.bundle "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>BigIsland</string>
    <key>CFBundleIdentifier</key><string>com.nurma.bigisland</string>
    <key>CFBundleExecutable</key><string>BigIsland</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>LSMinimumSystemVersion</key><string>14.4</string>
    <key>LSUIElement</key><true/>
    <key>NSDocumentsFolderUsageDescription</key><string>Чтобы показывать новые скриншоты на острове.</string>
    <key>NSAudioCaptureUsageDescription</key><string>Чтобы менять громкость отдельных приложений.</string>
    <key>NSDesktopFolderUsageDescription</key><string>Чтобы показывать новые скриншоты на острове.</string>
</dict>
</plist>
EOF

# Требование по bundle id, а не по хэшу: macOS не будет заново спрашивать доступ к папкам после каждой пересборки.
codesign --force --sign - --identifier com.nurma.bigisland -r='designated => identifier "com.nurma.bigisland"' "$APP"

pkill -x BigIsland || true
rm -rf /Applications/BigIsland.app
cp -R "$APP" /Applications/
open /Applications/BigIsland.app
echo "Установлено и запущено: /Applications/BigIsland.app"
