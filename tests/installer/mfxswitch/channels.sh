# Match the manager and provider in the packaged app under test.
channel_flag=
channel_root=fsr4-native-macos
if [[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") == org.fsr4mac.installer.local ]]; then
    channel_flag=-DOMNISCALE_LOCAL
    channel_root=fsr4-native-macos-local
fi
