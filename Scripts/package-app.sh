#!/bin/zsh
set -euo pipefail

PROJECT_ROOT="${0:A:h:h}"
BUILD_ROOT="$PROJECT_ROOT/.build/release"
DIST_ROOT="$PROJECT_ROOT/dist"
APP_BUNDLE="$DIST_ROOT/QuotaGlance.app"
CONTENTS="$APP_BUNDLE/Contents"

cd "$PROJECT_ROOT"
swift build -c release

if [[ "$APP_BUNDLE" != "$PROJECT_ROOT/dist/QuotaGlance.app" ]]; then
    print -u2 "Refusing to package into an unexpected path: $APP_BUNDLE"
    exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Helpers" "$CONTENTS/Resources"

cp "$BUILD_ROOT/QuotaGlance" "$CONTENTS/MacOS/QuotaGlance"
cp "$BUILD_ROOT/QuotaGlanceStatusBridge" "$CONTENTS/Helpers/QuotaGlanceStatusBridge"
cp "$BUILD_ROOT/quota-glance" "$CONTENTS/Helpers/quota-glance"
cp "$PROJECT_ROOT/Packaging/Info.plist" "$CONTENTS/Info.plist"
cp "$PROJECT_ROOT/Sources/QuotaGlance/Resources/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"

chmod 755 \
    "$CONTENTS/MacOS/QuotaGlance" \
    "$CONTENTS/Helpers/QuotaGlanceStatusBridge" \
    "$CONTENTS/Helpers/quota-glance"

codesign --force --deep --sign - "$APP_BUNDLE"
touch "$APP_BUNDLE"

print "$APP_BUNDLE"
