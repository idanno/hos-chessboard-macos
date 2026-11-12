# Direct HOS USB on iPad

The optional **HOSBoard-iPad-USB** scheme contains the iPad app and a USBDriverKit extension for the HOS board (`0925:1010`). It uses a USB data connection between the board and an M-series iPad. The ordinary **HOSBoard-iPad** scheme remains available for touch and ChessUp Bluetooth, including simulator and Personal Team builds.

The USB implementation needs device validation. It has not been installed or tested with the HOS board on the iPad. The existing installed app is unchanged.

## Validation on October 30, 2026

- `make ios-usb-check` built the arm64 iPad app and DriverKit extension and passed Xcode's embedded-binary validation.
- Seven simulator tests passed for the USB message format, captured starting-position data, malformed reports, input errors, and LED errors. The six existing iPad core tests also passed during this change.
- `make app` rebuilt the macOS app successfully.
- Signing the USB-capable app failed with the Personal Team limitation below. USB installation and physical board behavior on iPad remain unverified.

## Signing requirement

An Apple Developer Program team and provisioning profiles with DriverKit capabilities are required. A free Personal Team cannot sign the containing app. On October 30, 2026, Xcode 27.2 rejected a signing probe for this app and the currently selected Personal Team with:

> Personal development teams, including "Daniel Merchant", do not support the DriverKit Communicates with Drivers capability.

Enabling Developer Mode on the iPad does not remove this provisioning requirement. The probe did not replace the installed app.

The two targets use these identifiers and entitlements:

| Target | Bundle identifier | Entitlements |
| --- | --- | --- |
| HOSBoard-iPad-USB | `com.merchant.hosboard.ipad` | `com.apple.developer.driverkit.communicates-with-drivers = true` |
| HOSUSBDriver | `com.merchant.hosboard.ipad.hosusb` | `com.apple.developer.driverkit = true`, `com.apple.developer.driverkit.transport.usb` |

The driver entitlement uses Apple's development USB transport wildcard (`idVendor` is the string `*`). Its `Info.plist` matches only vendor `0x0925`, product `0x1010`, HID interface class `3`. The wildcard entitlement does not broaden the driver's device matching. Apple DTS confirms that development profiles use this wildcard and the entitlement dictionary must match the provisioning profile; narrowing it to integer `2341` requires a matching approved profile ([Apple DTS explanation](https://developer.apple.com/forums/thread/792031)). Distribution requires Apple's approval for the USB transport entitlement and a distribution profile with matching values; the checked-in entitlement is for development.

In Xcode, select a qualifying team for both **HOSBoard-iPad-USB** and **HOSUSBDriver**, and enable automatic signing. Enable the matching DriverKit capabilities for the app identifiers in your developer account if Xcode requests them. The app and embedded driver must be signed by the same team. This app does not request access to drivers from other teams.

Apple's setup and capability documentation:

- [Creating drivers for iPadOS](https://developer.apple.com/documentation/driverkit/creating-drivers-for-ipados)
- [Requesting entitlements for DriverKit development](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development)
- [DriverKit Communicates with Drivers entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.driverkit.communicates-with-drivers)
- [USB transport entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.driverkit.transport.usb)

## Build

Compile and package both targets without signing or installing:

```sh
make ios-usb-check
```

Build with a qualifying team after provisioning is configured:

```sh
DEVELOPMENT_TEAM=YOUR_TEAM_ID make ios-usb
```

Both commands use `build/iOS-USB` as their Derived Data directory. The containing app is `build/iOS-USB/Build/Products/Debug-iphoneos/HOSBoard.app`; its `SystemExtensions` directory contains `com.merchant.hosboard.ipad.hosusb.dext`. The unsigned check produces an app that cannot be installed.

The driver uses the DriverKit SDK and the app uses the iOS SDK. When calling `xcodebuild` directly, use `-destination 'generic/platform=iOS'` without a global `-sdk iphoneos`, which would override the driver's SDK. The USB scheme supports physical iPads only. Use `make ios` and **HOSBoard-iPad** for simulator builds.

## Install and connect

1. Select **HOSBoard-iPad-USB** and the connected, unlocked M-series iPad in Xcode. Keep Developer Mode enabled. Run after both targets have valid signing profiles. This build has the same app identifier as the regular iPad app and replaces that app when installed.
2. On the iPad, open **Settings → General → Drivers** and enable the HOS USB driver. The included Settings bundle also exposes driver controls under the app's Settings page.
3. Connect the powered HOS board to the iPad with a USB data cable and the appropriate USB-C adapter or powered hub if needed.
4. Open HOS Board and select its HOS USB connection. Read the connection status before moving pieces.

After installation, validate board discovery, the initial position, piece lifts and placements, a complete legal move, LED guidance, unplug/replug, and leaving/returning to the app. A successful unsigned build checks compilation and packaging; it does not establish that iPadOS will grant the USB interface or that the hardware protocol works on the iPad.

## Source layout

- `Drivers/HOSUSBDriver`: USBDriverKit extension and device matching.
- `Drivers/Shared/HOSUSBProtocol.h`: bounded driver/app message ABI.
- `Sources/HOSUSBTransport.swift`: iPad driver connection and report delivery.
- `Sources/HOSUSBReport.swift`: report decoding.
- `Sources/iOSBridgingHeader.h`: public IOKit interfaces exposed to Swift for the USB target.
- `iOS/HOSBoard-USB.entitlements`: containing app capability.

The USB app target defines `HOS_USB_DRIVER` for Swift and Clang. The ordinary iPad target does not embed or require the driver. The macOS app continues to use its existing HID transport.
