# Isolated Android integration checks

These checks use a disposable emulator and `android/fixtures/host.py`. The fixture binds only `127.0.0.1`, serves invented data, records command JSON, and has no hardware bridge, subprocess execution, or provider integration. Its fixed credentials are test data. Never expose it as a production host.

`IntegrationsTest` requires the explicit `macrcFixture=true` argument, an API 33+ SDK emulator model, a supplied certificate pin, and a response identifying **macRC Fixture Mac** before invoking any actions. It installs a fake pairing configuration in that emulator. Use a dedicated AVD; never run this against a personal phone or personal emulator. The native control tests cover provider templates and callbacks, not rendering by every vendor's Device Controls panel.

## Setup

From the repository root, build without targeting devices:

```sh
export JAVA_HOME='/Applications/Android Studio.app/Contents/jbr/Contents/Home'
export ANDROID_HOME="$HOME/Library/Android/sdk"
android/gradlew -p android --no-daemon assembleDebug assembleDebugAndroidTest
mkdir -p work
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
  -keyout work/fixture-key.pem -out work/fixture-cert.pem \
  -subj /CN=macRC.fixture -days 2
chmod 600 work/fixture-key.pem
python3 -c 'import ssl,hashlib,pathlib; print(hashlib.sha256(ssl.PEM_cert_to_DER_cert(pathlib.Path("work/fixture-cert.pem").read_text())).hexdigest())'
```

Save the printed SHA-256 pin. In another terminal, run the fixture:

```sh
python3 android/fixtures/host.py --cert work/fixture-cert.pem \
  --key work/fixture-key.pem --record work/fixture-commands.json
```

Prepare a new AVD named `macRC_Test` in the **separate** `work/avd` directory, using an installed API 33+ system image. The recorded validation used API 37 Google Play ARM64. In that AVD's `config.ini`, disable both cameras and audio input/output:

```ini
hw.audioInput = no
hw.audioOutput = no
hw.camera.back = none
hw.camera.front = none
```

Launch with a separate ADB server (5047), excluding USB, and explicit emulator ports. Use an unused port pair; the commands below use 5588/5589.

```sh
ANDROID_USER_HOME="$PWD/work/android-user" \
  "$ANDROID_HOME/platform-tools/adb" -P 5047 --one-device macrc-no-usb start-server
ANDROID_AVD_HOME="$PWD/work/avd" ANDROID_ADB_SERVER_PORT=5047 \
ADB_SERVER_SOCKET=tcp:127.0.0.1:5047 \
  "$ANDROID_HOME/emulator/emulator" -avd macRC_Test -port 5588 \
  -no-window -no-audio -no-snapshot -no-boot-anim -gpu swiftshader_indirect -no-metrics
```

In a third terminal, connect only to that emulator. Wait for `sys.boot_completed` to return `1` before installing:

```sh
export ANDROID_HOME="$HOME/Library/Android/sdk"
"$ANDROID_HOME/platform-tools/adb" -P 5047 connect 127.0.0.1:5589
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 shell getprop sys.boot_completed
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 install -r android/app/build/outputs/apk/debug/app-debug.apk
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 install -r android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
```

## Device Controls

Set `FIXTURE_PIN` to the printed pin, then run with explicit emulator selection. Do **not** use `connectedAndroidTest`, which can discover other devices.

```sh
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 shell am instrument -w \
  -e macrcFixture true -e fixturePin "$FIXTURE_PIN" \
  -e class com.macrc.system.IntegrationsTest \
  com.macrc.test/androidx.test.runner.AndroidJUnitRunner
```

Expect `OK (2 tests)` with no skipped tests. The recording contains Lock, Unlock, Sleep, volume `0.55`, brightness `0.75`, and a fake Codex trigger. These requests cannot reach real hardware. Unsupported IDs/types return `RESPONSE_UNKNOWN`. Wake is deliberately omitted, so the tests do not emit even fixture UDP magic packets.

## Automatic pairing

Run `com.macrc.system.AutomaticPairingTest` with the same `macrcFixture` and `fixturePin` arguments and explicit owned emulator selection. It replaces the emulator’s test pairing, waits for the phone’s comparison code, and verifies that the app waits for confirmation even when the fake host auto-approves. After confirmation it checks the learned pin and the fixture hostname. No remote control commands are sent.

## Quick Settings

After the tests configured the emulator, add the actual native tile and open its panel:

```sh
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 shell cmd statusbar add-tile com.macrc/.system.QuickSettingsTile
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 shell cmd statusbar expand-settings
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 shell dumpsys activity service com.android.systemui/.SystemUIService
```

Confirm macRC's tile reads **Lock Mac** with active state `2`. Only while that fixture remains reachable, test a native tile click:

```sh
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 shell cmd statusbar click-tile com.macrc/.system.QuickSettingsTile
```

The recording should gain exactly one fake `{"type":"power","action":"lock"}` command. Stop the fixture with Control-C, collapse/reopen the shade, and inspect again: the tile becomes **Wake Mac**, inactive state `1`. Do not click while offline: that branch intentionally sends UDP magic packets.

The manifest uses a passive tile so SystemUI requests a refresh on panel opening. Active tiles require the app to request refreshes explicitly; see [Android TileService](https://developer.android.com/reference/android/service/quicksettings/TileService#META_DATA_ACTIVE_TILE).

## Cleanup

Stop the fixture with Control-C if still running. Stop only the dedicated emulator and its private ADB server:

```sh
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 emu kill
"$ANDROID_HOME/platform-tools/adb" -P 5047 kill-server
```

All generated certificates, private keys, AVD files and command recordings belong under ignored `work/`. Do not commit them. No real Mac host app needs to be running for these checks.

## Actual quota notification delivery

`QuotaNotificationTest` uses only invented quota data and needs no HTTPS server or pairing token. It requires `macrcFixture=true`, an API 33+ SDK emulator model and notification permission. Build/install the app and AndroidTest APKs using the same dedicated AVD/private ADB procedure above, then run:

```sh
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 shell pm grant com.macrc android.permission.POST_NOTIFICATIONS
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 shell am instrument -w \
  -e macrcFixture true -e class com.macrc.system.QuotaNotificationTest \
  com.macrc.test/androidx.test.runner.AndroidJUnitRunner
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 shell pm revoke com.macrc android.permission.POST_NOTIFICATIONS
```

Expect `OK (1 test)` with no skips. The test calls the real quota scheduler with a synthetic five-second expiry, waits for the real AlarmManager → receiver → NotificationManager path, and checks the posted notification's title, estimated-reset message, channel and content intent. It allows up to 150 seconds for inexact scheduling; this is not an exact-delivery guarantee. It cancels the test alarm/notification and restores the saved timestamp in finally. The recorded API 37 run delivered in about five seconds. Revoke permission after the test finishes (revocation can stop an app process, so it is deliberately outside the instrumentation), then stop the owned emulator/private ADB server. Audio/cameras remain disabled throughout. No network, provider, input, power or Wake operation runs.

## Native keyboard forwarding boundary

`com.macrc.ui.KeyboardBridgeTest` needs only the explicit `macrcFixture=true` argument and an SDK emulator model. It constructs the actual EditText/InputConnection bridge on the Android main thread with an in-memory sender and verifies Unicode commit, both UTF-16 and code-point deletion methods, Backspace down/up handling, Return, Escape and editor-action Return. It needs no HTTPS server, token or notification permission and sends no Mac input. After building/installing both APKs on the dedicated emulator:

```sh
"$ANDROID_HOME/platform-tools/adb" -P 5047 -s emulator-5588 shell am instrument -w \
  -e macrcFixture true -e class com.macrc.ui.KeyboardBridgeTest \
  com.macrc.test/androidx.test.runner.AndroidJUnitRunner
```

Expect `OK (1 test)` with no skips. Stop only the owned silent emulator/private ADB server afterward. This checks the native input boundary, not every physical IME's composition behavior.

## Device Controls picker limitation on the recorded API 37 image

A separate rendering probe on 2026-11-12 opened the native provider selector both directly and from the visible Device controls Quick Settings tile. The image advertises `android.software.controls`, and SystemUI's listing diagnostics report one available service, but `ControlsProviderSelectorActivity` renders a blank content FrameLayout with no selectable provider or text. Reopening did not expose a usable list. The non-exported main ControlsActivity cannot be started directly by the shell; no privilege bypass was attempted.

This is insufficient evidence to verify native panel rendering. Do not count it as a passing UI test or infer that every Android vendor behaves the same. The earlier native provider/template/callback tests remain the execution evidence. Recheck through a working Device Controls UI on a physical device or another system image. No control, Wake packet, Mac host connection or provider prompt was sent during this probe. Diagnostics/screenshots remain under ignored `work/android-controls-*` and `work/android-systemui-controls*`; the dedicated emulator and private ADB server were stopped afterward.
