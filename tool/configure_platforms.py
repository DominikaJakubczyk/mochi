from pathlib import Path
import plistlib
import re
import shutil
import xml.etree.ElementTree as ET


root = Path(__file__).resolve().parents[1]
android = root / 'android/app/src/main/AndroidManifest.xml'
if android.exists():
    ns = 'http://schemas.android.com/apk/res/android'
    ET.register_namespace('android', ns)
    tree = ET.parse(android)
    manifest = tree.getroot()
    required = (
        'android.permission.INTERNET',
        'android.permission.ACCESS_NETWORK_STATE',
        'android.permission.ACCESS_WIFI_STATE',
        'android.permission.CHANGE_WIFI_MULTICAST_STATE',
        'android.permission.ACCESS_FINE_LOCATION',
        'android.permission.ACCESS_COARSE_LOCATION',
        'android.permission.POST_NOTIFICATIONS',
        'android.permission.ACCESS_LOCAL_NETWORK',
        'android.permission.WRITE_EXTERNAL_STORAGE',
    )
    existing = {n.get(f'{{{ns}}}name') for n in manifest.findall('uses-permission')}
    for permission in required:
        if permission not in existing:
            item = ET.Element('uses-permission')
            item.set(f'{{{ns}}}name', permission)
            if permission == 'android.permission.WRITE_EXTERNAL_STORAGE':
                item.set(f'{{{ns}}}maxSdkVersion', '28')
            manifest.insert(0, item)
    application = manifest.find('application')
    if application is not None:
        application.set(f'{{{ns}}}label', 'Mochi')
        activity = application.find('activity')
        if activity is not None:
            activity.set(f'{{{ns}}}name', 'dev.mochi.transfer.MainActivity')
    tree.write(android, encoding='utf-8', xml_declaration=True)

    for filename in ('build.gradle.kts', 'build.gradle'):
        gradle = root / 'android/app' / filename
        if not gradle.exists():
            continue
        text = gradle.read_text()
        if filename.endswith('.kts'):
            text = re.sub(r'namespace\s*=\s*"[^"]+"', 'namespace = "dev.mochi.transfer"', text)
            text = re.sub(r'applicationId\s*=\s*"[^"]+"', 'applicationId = "dev.mochi.transfer"', text)
            text = re.sub(r'compileSdk\s*=\s*[^\n]+', 'compileSdk = 37', text)
            text = re.sub(r'minSdk\s*=\s*[^\n]+', 'minSdk = 24', text)
            text = re.sub(r'targetSdk\s*=\s*[^\n]+', 'targetSdk = 37', text)
            if 'isCoreLibraryDesugaringEnabled' not in text:
                text = text.replace('compileOptions {', 'compileOptions {\n        isCoreLibraryDesugaringEnabled = true', 1)
            if 'coreLibraryDesugaring(' not in text:
                text += '\ndependencies {\n    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")\n}\n'
        else:
            text = re.sub(r'namespace\s+"[^"]+"', 'namespace "dev.mochi.transfer"', text)
            text = re.sub(r'applicationId\s+"[^"]+"', 'applicationId "dev.mochi.transfer"', text)
            text = re.sub(r'compileSdk\s+[^\n]+', 'compileSdk 37', text)
            text = re.sub(r'minSdk\s+[^\n]+', 'minSdk 24', text)
            text = re.sub(r'targetSdk\s+[^\n]+', 'targetSdk 37', text)
            if 'coreLibraryDesugaringEnabled true' not in text:
                text = text.replace('compileOptions {', 'compileOptions {\n        coreLibraryDesugaringEnabled true', 1)
            if 'coreLibraryDesugaring ' not in text:
                text += "\ndependencies {\n    coreLibraryDesugaring 'com.android.tools:desugar_jdk_libs:2.1.5'\n}\n"
        gradle.write_text(text)

old_activity = root / 'android/app/src/main/kotlin/dev/mochi/mochi/MainActivity.kt'
if old_activity.exists():
    old_activity.unlink()

info = root / 'macos/Runner/Info.plist'
if info.exists():
    with info.open('rb') as f:
        values = plistlib.load(f)
    values['CFBundleDisplayName'] = 'Mochi'
    values['NSLocalNetworkUsageDescription'] = 'Mochi wykrywa urządzenia w Twojej sieci lokalnej i przesyła do nich pliki.'
    with info.open('wb') as f:
        plistlib.dump(values, f, sort_keys=False)

for filename in ('DebugProfile.entitlements', 'Release.entitlements'):
    entitlements = root / 'macos/Runner' / filename
    if entitlements.exists():
        with entitlements.open('rb') as f:
            values = plistlib.load(f)
        for key in ('com.apple.security.network.client', 'com.apple.security.network.server', 'com.apple.security.files.user-selected.read-write', 'com.apple.security.files.downloads.read-write', 'com.apple.security.files.bookmarks.app-scope'):
            values[key] = True
        with entitlements.open('wb') as f:
            plistlib.dump(values, f, sort_keys=False)

macos_window = root / 'macos/Runner/MainFlutterWindow.swift'
if macos_window.exists():
    macos_window.write_text((root / 'tool/MainFlutterWindow.swift').read_text())

project = root / 'macos/Runner.xcodeproj/project.pbxproj'
if project.exists():
    project.write_text(project.read_text().replace('dev.mochi.mochi', 'dev.mochi.transfer'))

for filename in ('README.md', 'test/widget_test.dart'):
    generated = root / filename
    if generated.exists():
        generated.unlink()

for source in (root / 'tool/icons/android').glob('mipmap-*/ic_launcher.png'):
    destination = root / 'android/app/src/main/res' / source.parent.name / source.name
    if destination.parent.parent.exists():
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, destination)

macos_icon_set = root / 'macos/Runner/Assets.xcassets/AppIcon.appiconset'
if macos_icon_set.is_dir():
    for source in (root / 'tool/icons/macos').glob('app_icon_*.png'):
        shutil.copyfile(source, macos_icon_set / source.name)

windows_icon = root / 'windows/runner/resources/app_icon.ico'
if windows_icon.parent.is_dir():
    shutil.copyfile(root / 'tool/icons/windows/app_icon.ico', windows_icon)
