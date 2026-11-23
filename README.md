# macRC

A native remote control for your Mac: a small Go HTTPS/WebSocket daemon, a Swift menu bar app, SwiftUI iPhone/iPad clients, and a Kotlin/Compose Android client. No Electron, Flutter, or React Native.

Use macRC on a trusted local network and approve only devices you control.

## GitHub Actions builds

GitHub Actions runs the instructions in [the build workflow](.github/workflows/build.yml) on fresh GitHub-hosted machines. A push to `main`, a pull request targeting `main`, or a manual **Run workflow** starts three jobs in parallel. Each job checks out the code, runs its commands, and uploads the finished files from that run as downloads called **artifacts**.

Open **Actions → Build macRC → a successful run → Artifacts** to download:

| Artifact | What you get |
| --- | --- |
| `macRC-macOS-arm64` | An ad-hoc signed Apple Silicon app for local testing. |
| `macRC-iOS` | An iOS Simulator app and a separate unsigned device app, both with widgets. The device app needs signing in Xcode before it can be installed on an iPhone. |
| `macRC-Android-debug` | An installable debug APK. A debug APK from a different build machine may use a different signing key and require uninstalling the previous test build first. |

Artifacts expire after 14 days. These jobs use test builds and do not create a GitHub Release or publish to app stores. No signing credentials are needed to run the workflow. Click any job to see the output from each step, including the error if a build failed.

If you are publishing from a source ZIP, extract it first and initialize Git in the extracted `macRC` directory:

```sh
git init -b main
git add .
git commit -m "Initial public import"
```

Create an empty GitHub repository and follow its push instructions. Configure the commit author email before committing if you want to use GitHub's private noreply address. The first push to `main` starts the build.

## Current verification

- Go daemon builds; authentication, TLS identity, pairing, command validation, request replay, revocation, quota parsers and fake quota triggers have automated tests.
- The macOS menu app is built and ad-hoc signed. Routine verification does not launch it.
- Android debug APK builds; certificate-pin unit tests and Android lint pass. Pairing, dashboard/process/trackpad navigation, quota rendering, reserve failover, Device Controls callbacks and the native Quick Settings tile were checked in an isolated emulator against a fake host.
- Shared Swift networking and App Intents type-check. Native Swift checks verify certificate acceptance/rejection, timestamp decoding, missing metrics, failover/retry IDs, revocation and stop/restart cancellation without touching hardware or Keychain.
- Full iOS app and widget extension builds pass for both Simulator and unsigned arm64 devices with Xcode 27.2 / iOS SDK 27.2. Native Home/Lock Screen rendering, Shortcuts registration and a fake-host Shortcuts action are verified. Physical-device signing and real hardware controls remain separate checks.

## Build the Mac app

Requires macOS 13+, Go 1.23+ with cgo enabled, and Swift 5.9+ / Apple Command Line Tools.

```sh
make -C mac
```

The result is `mac/build/macRC.app`. Move it to Applications if desired, then open it yourself when ready to grant permissions. It starts its embedded daemon and advertises `_macrc._tcp` through Bonjour. Quit from the menu to stop both components. The embedded daemon also exits if its owning menu process disappears.

For automatic startup, keep one copy of `macRC.app` at a fixed location such as `/Applications`. Open **Host & Pairing Settings → Startup** and turn on **Launch macRC at login**. If macOS asks for approval, open **General → Login Items & Extensions** in System Settings and allow macRC. It starts when you sign in to your macOS account.

Remote Unlock and the optional Cider reader use the Mac Keychain. Background reads cannot display a Keychain prompt. If an optional credential is inaccessible, authorize or save it again from Host Settings. The default ad-hoc signature can change between builds. If you have a persistent signing identity, use it for each update so Keychain can recognize the same app:

```sh
make -C mac MACRC_SIGN_IDENTITY='Your macOS code-signing identity'
```

Host Settings shows all active IPv4/MAC addresses and the certificate fingerprint. HTTPS defaults to 8443; change the port in settings and apply the restart. Open that port in your Mac firewall for trusted local-network clients. The private bridge defaults to `/tmp/macrc.sock`; `MACRC_SOCKET` can select another path when launching the menu app.

Grant Accessibility to macRC in System Settings for pointer/keyboard/media-key control. macOS may request Local Network and Automation permission as applicable. Remote unlock is opt-in: save this login user's password in Host Settings; it stays in the Mac Keychain. Unlock requires the user's focused login password field; FileVault boot authentication and other users' sessions are outside its reach.

All apps follow the operating system’s light/dark appearance automatically. iOS and widgets share an adaptive teal accent and use system surfaces; Android selects its palette from the current OS theme, including system bars. The Mac menu/settings windows inherit macOS appearance.

## Connect a phone

1. Open macRC on the Mac. Enter its primary IP and optional reserve IP on the phone, or select a nearby Mac. The default port is 8443. Nearby discovery fills the advertised port, and Advanced lets you enter a custom port if discovery is unavailable.
2. Tap **Pair with Mac**. Compare the six-digit code on both screens, then choose **Codes match** on the phone and **Approve** on the Mac.
3. macRC saves the Mac’s certificate fingerprint and the issued credential, then learns interface addresses for Wake-on-LAN and failover. Existing pairings keep their saved fingerprint.

Brightness uses BetterDisplay on the Mac’s main display when its CLI/notification integration is enabled and responds. macRC falls back to macOS brightness control when BetterDisplay is unavailable. See the [BetterDisplay integration guide](https://betterdisplay.pro/guide/integration/cli-reference/).

Wake sends magic packets, then requests the native display-wake action once the host is reachable. Wake-on-LAN depends on Mac hardware, network configuration and macOS wake settings. A packet is a wake request, not proof that the Mac woke. Unsupported display brightness/software volume controls return an error instead of pretending success.

## Build Android

Requires JDK 17+, Android SDK Platform 37.0 and SDK build tools. Android Studio's bundled Java runtime works. The app supports Android 8+; Device Controls are enabled only on Android 11+.

```sh
export ANDROID_HOME="$HOME/Library/Android/sdk"
cd android
./gradlew assembleDebug
```

The installable debug APK is `android/app/build/outputs/apk/debug/app-debug.apk`. Install it on your phone when ready. Add **macRC Lock / Wake** from the Quick Settings tile editor, or add macRC actions from Android Device Controls. Notification permission is requested only when you press the notification button. Quota notifications use inexact alarms and can be delayed by Android battery policy.

## Build iOS

Install full Xcode with iOS support and XcodeGen (`brew install xcodegen`), then:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer scripts/build-ios.sh
```

This generates the project and compiles for the simulator without running it. To compile the physical-device app and widget without an Apple account or signing:

```sh
xcodebuild -project ios/macRC.xcodeproj -scheme macRC -configuration Debug \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ios/build/DeviceDerivedData CODE_SIGNING_ALLOWED=NO build
```

The result is `ios/build/DeviceDerivedData/Build/Products/Debug-iphoneos/macRC.app`, including its widget extension. This unsigned build verifies device compilation; it cannot be installed until signed.

For a physical device, open `ios/macRC.xcodeproj`, choose your development team for app and widget targets, provision the shared App Group `group.com.macrc.shared` and Keychain group, and build. Neither iOS target requests Apple's multicast networking entitlement. Declared Bonjour discovery remains available with Local Network permission. Wake-on-LAN sends only unicast magic packets to saved IPv4 addresses; whether a sleeping Mac receives them depends on the network's ARP state and hardware. Broadcast WoL is unavailable in this build; wake manually if unicast cannot reach the Mac. Choose your own bundle/app-group identifiers if provisioning requires unique identifiers and update the shared constants to match.

Widgets offer status, battery and quota rings; the medium Home Screen widget has Lock, Sleep and provider triggers. A separate Actions widget also provides those controls on the Lock Screen. Shortcuts exposes Lock, Unlock, Sleep, Wake, Volume and provider countdown actions. Widget status is timestamped cached information when the Mac is unreachable; WidgetKit controls refresh frequency. Long-running provider commands from widgets/Shortcuts remain subject to iOS background execution limits; the dashboard receives the eventual result.

## Quotas

Codex refresh uses its supported app-server rate-limit read, then falls back to local structured session observations. Antigravity uses a bounded isolated PTY for `/usage`; it never grants workspace trust or signs in on your behalf. In Host Settings, enter an already trusted project folder and apply the restart. The verified screen exposes separate Gemini, Claude/GPT and Gemini 4 Argon budgets. Cards keep these groups separate; the top-level widget summary uses Gemini models. Relative reset labels are shown as approximate; missing reset times remain unavailable. A normalized `antigravity-quota.json` export in the private app data directory remains available for alternate local exporters. No OAuth secrets are copied into macRC.

**Start 5h Window** sends a real small prompt through the installed provider CLI. Successful execution starts a persisted local countdown. A provider reset timestamp is authoritative; otherwise the countdown is labeled **Estimated**. Sending a prompt cannot restart an already-active provider allowance. A CLI failure creates no new timer. Active clients refresh provider observations every ten minutes.

## API keys and protocol

Host Settings includes API Keys & Devices: issue a labeled key, copy it once, and revoke it later. Paired tokens and static keys have the same remote privileges, and only hashes are stored on the Mac. iOS stores its token in Keychain; Android encrypts it with a per-device Keystore key and excludes preferences from backup/transfer.

[API protocol](docs/API_PROTOCOL.md), [OpenAPI](docs/openapi.json), and [JSON schemas](docs/protocol.schema.json) describe all routes and frames. Authenticated POST retries use `X-Request-ID` to avoid executing a command twice after an address failover. The admin key-management socket is local only.

Example read-only request from the Mac (set `MACRC_TOKEN` to an issued API key):

```sh
curl --cacert "$HOME/Library/Application Support/macRC/tls.crt" \
  -H "Authorization: Bearer $MACRC_TOKEN" \
  https://localhost:8443/api/v1/state
```

## Safe verification

```sh
scripts/verify-safe.sh
```

This builds and runs fixture-based checks, with temporary loopback sockets. It does not launch either app, submit model prompts, inject input, change the clipboard, terminate real processes, or exercise power, audio devices, volume, brightness, or playback.

[Isolated Android integration checks](docs/ANDROID_FIXTURE_TESTS.md) describe the separately selected silent emulator, loopback fixture, Device Controls tests and SystemUI tile check. They are intentionally excluded from the default verification script so it never discovers or installs onto connected devices.

macRC checks macOS Now Playing first. For Apple Music, keep Music open and choose **Allow Apple Music metadata** in Host Settings, then approve the macOS Automation request. When macOS supplies no track title, macRC can read the title and artist directly from Music. When macOS supplies no track title, the optional **Use Cider when macOS has no track title** setting lets macRC read Cider metadata. Turn it off if you only want native metadata and playback buttons. Create an external-application token in Cider with playback-read access, paste it directly into macRC (not chat), and save it. The token stays in Keychain; requests go only to `127.0.0.1:10767`, reject redirects, and read the documented, supported legacy v1 `now-playing` and `is-playing` endpoints. Native media-key playback controls work independently of metadata access. Cider authentication stays enabled. See [Cider’s API documentation](https://taproom.cider.sh/faq?article=playback-api).

[Isolated iOS UI checks](docs/IOS_FIXTURE_TESTS.md) cover fixture pairing, dashboard/quota display, trackpad navigation and token persistence on a specifically selected disposable simulator. They do not invoke any remote hardware controls.

Antigravity quota-source order is: explicit normalized export; an explicitly configured CLI quota folder; otherwise a fresh Antigravity-Manager cache for its selected AGY account, with CLI fallback when no usable cache exists. Manager cache observations expire after ten minutes and must be refreshed by Manager. macRC reads quota fields only and does not reuse Manager OAuth tokens.

## License

macRC is distributed under the [MIT License](LICENSE).
