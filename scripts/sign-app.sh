#!/bin/sh
# sign-app.sh APP IDENTITY : sign Hushprint.app with hardened runtime, inside-out as Neutron does:
# Sparkle's XPC services, Autoupdate, Updater.app and framework first, then the app.
set -eu
APP=${1:?app}; ID=${2:?identity}
SIGN="codesign --force --options runtime --timestamp -s"
SP="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
$SIGN "$ID" "$SP/XPCServices/Installer.xpc"
$SIGN "$ID" --preserve-metadata=entitlements "$SP/XPCServices/Downloader.xpc"
$SIGN "$ID" "$SP/Autoupdate"
$SIGN "$ID" "$SP/Updater.app"
$SIGN "$ID" "$APP/Contents/Frameworks/Sparkle.framework"
$SIGN "$ID" "$APP"
codesign --verify --deep --strict "$APP"
