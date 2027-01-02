# FlClash 9RT · VPN and tethering recovery

The default [Flutter entry point](../lib/main.dart) builds the standard client.
Use the [9RT entry point](../lib/main_9rt.dart) for an arm64 release that can
upgrade an existing 9RT install. Both builds take their version from pubspec.yaml.
Profiles, provisioning data and signing material stay outside the repository.
The client uses the Android VPN service. Downstream clients use the phone as their
gateway with automatic DNS and no manual HTTP proxy.

## Build and upgrade

With the project SDK and NDK selected, build the dedicated target. Prevent
Flutter from adding ABIs that have no corresponding core.

```sh
env 'ORG_GRADLE_PROJECT_disable-abi-filtering=true' flutter build apk --release \
  --target-platform android-arm64 --target lib/main_9rt.dart --dart-define=APP_ENV=stable
```

Gradle selects `dev.othercat.flclash.ninert` by the target path. Only this
release registers the optional accessibility service. Sign the unsigned APK
off-tree with the same 9RT signing identity. Check the package ID, a higher
version code, signer, ABI and alignment before installing in place.
Keep app data and the previous APK. Android can block a downgrade to an older
version code. For a rollback that retains data, rebuild the previous source
with the same signer and a version code accepted by the device.

The dashboard, exit check and recovery use the installed package identity.
They work without `NINERT_SEED_SHA256`. That optional define is reserved for
the existing first-install workflow. Omit it for ordinary upgrades and import
the shared YAML as a local profile when needed. Verify the selected profile,
VPN, DNS and sharing policy after updating. An update does not replace a
previously imported profile or grant accessibility access.

## Protect a shared connection

1. Start FlClash 9RT with a working profile and approve the Android VPN prompt.
2. Open **Dashboard → VPN protection → Open VPN settings**. Select the gear next to
   FlClash 9RT and enable **Always-on VPN** and **Block connections without VPN**.
3. Open **Hotspot & tethering** from the protection panel. Verify **Use VPN for
   connected devices** in the system UI. Some builds hide its value from apps.
4. Confirm the VPN works before starting the hotspot or USB tethering.

The tethering policy belongs to the OS. Always-on alone can leave a cellular
upstream available when the VPN stops. Blocking can take the phone and its
clients offline together. Turn off sharing before disabling these protections.

The running 9RT dashboard checks the exit for one HTTPS destination on
`speed.cloudflare.com`. Android binds resolution and the request to the app's VPN.
The check may time out if that endpoint is unavailable. It never retries via the
ordinary network. Other destinations can match different profile rules.

## What happens after an interruption

- **VPN process exits while the app survives.** An eligible always-on session gets
  one delayed restart attempt, with at least 60 seconds between attempts. A normal
  stop cancels recovery. The dashboard explains how to disable always-on first.
- **Android force-stops the whole app.** Open FlClash again. On initialization the
  app checks the policy, existing consent, selected profile and active VPNs before
  requesting a connection. It cannot schedule a restart while force-stopped.
  Android may also disable **Sharing restore**. The VPN can reconnect while
  automatic tethering after the next reboot remains unavailable.
- **Phone reboots.** Optional sharing restore uses the previous boot's actual
  tethering state. Enable **Sharing restore** in Android Accessibility through
  **Manage sharing restore**. Keep the USB tethering tile on the first Quick
  Settings page and a data cable connected if USB recovery is needed.

Sharing restore requires Android API 36 or later and compatible LineageOS controls.
Accessibility grants broad UI access. The service filters events to Settings and
System UI and looks for specific sharing controls. It waits for screen unlock,
always-on, blocking and an OS-validated VPN owned by this app with a default IPv4
route. It confirms the sharing policy on screen before operating a switch. Network
validation does not establish that a particular proxy server is reachable.

Settings and Quick Settings may briefly appear. The service checks tethering
callbacks and requests Home at most once if the original Settings window still has
focus. Missing or ambiguous controls can prevent restoration. A client that joined
another Wi-Fi network may need to select the hotspot again. Disable **Sharing
restore** in Android Accessibility to opt out. This leaves Android's VPN policy intact.

## If the dashboard says “Sharing restore is disconnected”

The dashboard checks on launch and resume. If a previously used service remains
disconnected after a short recheck, it shows a silent reminder. This can also
happen after you turn the service off yourself. Dismiss the reminder if you want
to keep it off.

To restore automatic tethering, tap **Open Accessibility**, select **FlClash 9RT ·
Sharing restore**, and turn on the main service switch. Confirm the system prompt
if shown. The shortcut is optional. Return to FlClash and check that the reminder
clears once the service reconnects. If the button cannot open Settings, go to
**Android Settings → Accessibility** manually. FlClash cannot grant itself access.

## Offline checks

From the repository root, with Flutter dependencies resolved and a Kotlin/JVM
compiler available, run the following in a shell with a writable temporary directory.

```sh
flutter test --no-pub test/common/ninert_vpn_exit_test.dart \
  test/providers/ninert_reopen_test.dart test/widgets/ninert_vpn_protection_test.dart
out="$(mktemp -d)"
kotlinc android/app/src/main/kotlin/com/follow/clash/RestorePlan.kt \
  test/android/RestorePlanCheck.kt -d "$out" &&
  kotlin -classpath "$out" com.follow.clash.RestorePlanCheckKt
```

The JVM checks cover boot selection, action ordering, completion and the focus
guard. Verifying actual tethering, VPN ownership and downstream exits requires a
compatible device and independent network checks.
