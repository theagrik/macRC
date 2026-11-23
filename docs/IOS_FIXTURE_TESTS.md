# Isolated iOS UI verification

The `macRCFixture` Xcode scheme builds a simulator-only UI test for reserve-address failover during pairing/relaunch, dashboard/quota rendering, full-screen process-manager CPU/memory ordering and search, trackpad navigation and Keychain credential persistence across app relaunch. It enters unreachable primary `127.0.0.2` and loopback reserve `127.0.0.1`, both on port `18443` selected under Advanced. It confirms the comparison code on the phone, verifies the automatically saved pin against the test certificate, checks the fixture hostname, and never reaches live hardware. Keep simulator signing enabled so the test build can access Keychain. The guarded medium-widget check presses Lock, Sleep and both quota triggers only after verifying both loopback addresses, the fixture port and its ephemeral certificate pin; the fake server records the request without executing it. The server is `android/fixtures/host.py`, which is shared with Android checks and can only return invented state and record requests.

Run from the repository root. Full Xcode with an iOS Simulator runtime, XcodeGen and Python 3 are required. First generate a fresh fixture certificate under ignored `work/`:

```sh
mkdir -p work
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
  -keyout work/ios-ui-key.pem -out work/ios-ui-cert.pem \
  -subj /CN=macRC.fixture -days 2
chmod 600 work/ios-ui-key.pem
python3 -c 'import ssl,hashlib,pathlib; print(hashlib.sha256(ssl.PEM_cert_to_DER_cert(pathlib.Path("work/ios-ui-cert.pem").read_text())).hexdigest())' > work/ios-ui-pin.txt
```

In another terminal, start the loopback-only fixture:

```sh
python3 android/fixtures/host.py --cert work/ios-ui-cert.pem \
  --key work/ios-ui-key.pem --record work/ios-fixture-commands.json
```

Create a new disposable test phone, using an installed device type/runtime from `xcrun simctl list`. Never select a physical device or an existing personal simulator. For the verified Xcode installation:

```sh
xcrun simctl create macRC_Fixture_Test \
  com.apple.CoreSimulator.SimDeviceType.iPhone-17 \
  com.apple.CoreSimulator.SimRuntime.iOS-27-2
```

Save that command's new UUID as `FIXTURE_DEVICE_ID`, then generate and test with explicit selection:

```sh
xcodegen generate --spec ios/project.yml
xcodebuild -project ios/macRC.xcodeproj -scheme macRCFixture \
  -configuration Debug -sdk iphonesimulator \
  -destination "platform=iOS Simulator,id=$FIXTURE_DEVICE_ID" \
  -derivedDataPath ios/build/FixtureData -parallel-testing-enabled NO \
  CODE_SIGN_IDENTITY=- MACRC_FIXTURE_PIN="$(cat work/ios-ui-pin.txt)" test
```

The scheme supplies the public pin through the test bundle's generated Info.plist. Without an override it uses the public certificate embedded in the check target; its matching private key is deliberately not in the repository. The documented ephemeral certificate path makes the check reproducible from a fresh clone. No production certificate validation is relaxed.

Expect six passing tests and `TEST SUCCEEDED`. The Home Screen gallery check opens the Home Screen widget gallery, selects macRC, verifies the status widget preview, installs the small status widget, exits editing and verifies that both Codex and Antigravity quota rings appear in its Home Screen accessibility tree. Gallery and installed-widget screenshots are retained as XCTest attachments. It never presses widget actions. The gallery test can be selected alone with `-only-testing:macRCUITests/FixtureUITests/testWidgetGalleryRegistration`; use an English-language disposable simulator. Navigation/state checks send no control actions. The complete suite's recording must contain exactly ten ordered objects: `[{"type":"power","action":"lock"},{"type":"volume","value":0.55},{"type":"power","action":"unlock"},{"type":"power","action":"sleep"},{"fixture_trigger":"codex"},{"fixture_trigger":"antigravity"},{"type":"power","action":"lock"},{"type":"power","action":"sleep"},{"fixture_trigger":"codex"},{"fixture_trigger":"antigravity"}]`: six Shortcuts requests followed by the four medium-widget actions. The test allows eight seconds for each WidgetKit intent transaction/animation to settle before the next tap. Its test polls `/fixture/commands` using the exact ephemeral TLS pin and waits for receipt before finishing. `testWidgetFixtureAction` requires the reserve-pairing test to have completed on the same owned simulator with the same certificate. It is intended for this dedicated sequence, not a personal simulator. The test expects a fresh unpaired simulator; use a new device for each run or erase only a disposable device you created for this test.

Stop the fixture with Control-C. Shut down only the UUID you created:

```sh
xcrun simctl shutdown "$FIXTURE_DEVICE_ID"
```

These UI checks are excluded from `verify-safe.sh` so routine builds never choose a simulator/device or launch an app automatically. Physical-device provisioning, live network discovery, Siri voice invocation, Wake execution and hardware behavior require separate verification. Home/Lock Screen rendering is covered by the simulator checks.

## Optional notification delivery check

After fixture pairing on the owned simulator, stop the default server and restart it with the same certificate, `--window-seconds 20` and a separate recording file. Run only the notification check with the explicit opt-in build setting:

```sh
python3 android/fixtures/host.py --cert work/ios-ui-cert.pem \
  --key work/ios-ui-key.pem --window-seconds 20 --record work/ios-notification-actions.json
```

In another terminal:

```sh
xcodegen generate --spec ios/project.yml
xcodebuild -project ios/macRC.xcodeproj -scheme macRCFixture \
  -configuration Debug -sdk iphonesimulator \
  -destination "platform=iOS Simulator,id=$FIXTURE_DEVICE_ID" \
  -derivedDataPath ios/build/FixtureData -parallel-testing-enabled NO \
  -only-testing:macRCUITests/NotificationFixtureUITests/testResetNotificationDelivery \
  CODE_SIGN_IDENTITY=- MACRC_NOTIFICATION_FIXTURE=1 \
  MACRC_FIXTURE_PIN="$(cat work/ios-ui-pin.txt)" test
```

The test checks the saved endpoint/port and certificate pin, grants notification permission only on the disposable simulator, presses the fake Codex trigger, waits for its countdown, backgrounds the app and verifies the actual `Codex window reset` notification. An XCTest screenshot is retained. Expect one passing test and exactly one `fixture_trigger: codex` record. The check skips by default without the opt-in setting, so the ordinary suite retains six passing tests plus this skipped notification test. The default fake quota window stays five hours. Stop the server and shut down the owned simulator afterward.

## Lock Screen rendering

`testWidgetLockScreenGallery` uses Notification Center to enter wallpaper customization, installs the rectangular status and action widgets, saves the wallpaper and returns to the simulator cover sheet. It verifies Lock, Sleep and both quota-action accessibility labels and retains a screenshot. No action is pressed. Start from a fresh owned simulator: existing filled Lock Screen slots prevent adding another pair. On the tested iOS 27.2 runtime, allowing boot completion and running the Home gallery check first also ensures WidgetKit registration is ready. To run only the rendering checks without a server or pairing credentials:

```sh
xcodebuild -project ios/macRC.xcodeproj -scheme macRCFixture \
  -configuration Debug -sdk iphonesimulator \
  -destination "platform=iOS Simulator,id=$FIXTURE_DEVICE_ID" \
  -derivedDataPath ios/build/FixtureData -parallel-testing-enabled NO \
  -only-testing:macRCUITests/FixtureUITests/testWidgetGalleryRegistration \
  -only-testing:macRCUITests/FixtureUITests/testWidgetLockScreenGallery \
  CODE_SIGN_IDENTITY=- test
```

Expect two passing tests. The verified unpaired Lock Screen shows Sleeping / Unreachable, reserved battery space (—), both unavailable quota rings and all four action buttons. This does not verify physical-device locked authentication or action execution from that screen.

## Native Shortcuts catalog

`testShortcutsCatalog` opens the simulator's Shortcuts app, navigates Library → Apps → macRC and verifies all six visible titles: Lock Mac, Unlock Mac, Sleep Mac, Wake Mac, Mac Volume and Start AI Window. It captures the catalog and presses no action tile. Run it alone with `-only-testing:macRCUITests/FixtureUITests/testShortcutsCatalog`; a fixture server or saved pairing is unnecessary. Expect one passing test. This verifies OS registration/catalog presentation, not Siri voice invocation or execution from Shortcuts.

## Guarded Shortcuts execution

`testShortcutsFixtureExecution` requires fixture pairing first. It verifies the saved loopback primary/reserve, port and ephemeral TLS pin, reads a pinned baseline command record, and opens macRC in the native Shortcuts app. It invokes Lock, enters 55 in the system-hosted Volume percent prompt, invokes Unlock and Sleep, then selects Codex and Antigravity separately in the system-hosted provider chooser. It verifies exactly six added requests in that order, including numeric volume 0.55 and the distinct provider routes, and retains screenshots. Eight-second settle intervals allow the OS intent transaction to finish before the next action. Wake is never invoked because it sends UDP before HTTPS. Select the reserve-pairing test and this test together on a fresh owned simulator, using the same default fixture server and MACRC_FIXTURE_PIN override. Expect two passing tests and the six fake requests. The widget callback test preserves the baseline so it can run afterward in the complete suite. Record comparison preserves numeric JSON values and checks the exact ordered baseline plus new requests. This verifies native Shortcuts routing and parameter resolution against invented state. Siri voice, Wake execution and real hardware behavior remain separate.
