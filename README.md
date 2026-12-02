<p align="center">
  <img src="assets/icon.png" width="128" height="128" alt="KEFbar icon">
</p>

<h1 align="center">KEFbar</h1>

<p align="center">
  Control KEF wireless speakers from the Mac menu bar,<br>
  and make the Mac's volume keys work with them.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-27%2B-000000?logo=apple&logoColor=white" alt="macOS 27 or later">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#install">Install</a> ·
  <a href="#setting-up">Setting up</a> ·
  <a href="#development">Development</a>
</p>

<p align="center">
  <img src="assets/panel.png" width="430" alt="The KEFbar panel under the menu bar: volume, inputs and power for a speaker named Living Room">
</p>

## Why

I play music from my Mac to a pair of LS50 Wireless II through a USB-to-optical adapter. A digital
output like that has no volume control, so the volume keys do nothing and every adjustment means
opening the KEF Connect app on a phone. KEFbar puts the speaker's volume where the Mac's own volume
normally is.

## Features

- **Volume, input and power** from a menu bar panel.
- **Volume keys.** Pick the Mac audio output that feeds the speaker. While that output is selected,
  the volume and mute keys control the speaker and show an on-screen indicator like the system one.
  On any other output the keys behave as usual. Hold Option and Shift for small steps.
- **Volume limit.** Set the loudest level you want; that level becomes 100% in the panel and for the
  keys, with a small lock to remind you it is your own limit. The KEF app and the remote can still
  go above it.
- **Stays out of the way.** No Dock icon unless Settings is open, and an option to hide the menu
  bar icon when no speaker can be reached, for a laptop that leaves the house.

<p align="center">
  <img src="assets/indicator.png" width="430" alt="The volume indicator under the menu bar, with a lock at the end of the bar">
  <br>
  <sub>The indicator shown by the volume keys, here at the volume limit.</sub>
</p>

## Requirements

- macOS 27 or later.
- A KEF speaker that is set up with the KEF Connect app, on the same network as the Mac.

| Speaker | Status |
| --- | --- |
| LS50 Wireless II | Developed and tested with it. |
| LS60 Wireless, LSX II, LSX II LT | Same network interface, so they should work. Nobody has tried yet. |
| LS50 Wireless and LSX (first generation) | Not supported: they use a different interface. |

## Install

There is no packaged release yet, so for now you build it yourself. You need Xcode 27.

```sh
git clone https://github.com/TimotheFCN/kefbar.git
cd kefbar
xcodebuild -project KEFbar.xcodeproj -scheme KEFbar -configuration Release -derivedDataPath build build
open build/Build/Products/Release/KEFbar.app
```

Or open `KEFbar.xcodeproj` in Xcode and run the `KEFbar` scheme.

## Setting up

1. Open KEFbar. macOS asks whether it may find devices on your local network: allow it.
2. Your speaker shows up in the window. Click **Add**. If it does not show up, enter its IP address.
3. For the volume keys, choose the output that feeds the speaker under **Mac Volume Keys**, then
   click **Allow…** next to Keyboard access and turn KEFbar on in
   System Settings › Privacy & Security › Device Control and Data Access. If KEFbar is not in
   that list, add it with the **+** button.

To get back to Settings later, use the gear in the panel, or simply open KEFbar again.

<p align="center">
  <img src="assets/settings.png" width="380" alt="The Settings window: volume limit, quick controls, Mac volume keys and app options">
</p>

### Permissions

| Permission | Why |
| --- | --- |
| Local Network | The speaker is controlled over your network. Nothing is sent to the internet. |
| Device Control and Data Access | macOS requires it for an app that intercepts keys. KEFbar only looks at the volume and mute keys, and only while the chosen output is selected. Without it everything else still works. |

## Development

The app is in `KEFbar/`. The logic lives in three Swift packages, each with its own tests:

| Package | Contents |
| --- | --- |
| `Packages/KEFKit` | Finding speakers and talking to them. |
| `Packages/SystemVolumeKit` | The Mac side: audio outputs, volume keys, volume scale. |
| `Packages/KEFbarCore` | The app's behaviour, without any views. |

```sh
swift test --package-path Packages/KEFKit
swift test --package-path Packages/SystemVolumeKit
swift test --package-path Packages/KEFbarCore
```

The bundle identifier, version and signing are set in `Config/KEFbar.xcconfig`. The default is a
build signed only for your own Mac. macOS ties the keyboard permission to the code signature, so
with a local build you have to remove KEFbar from the list in System Settings and add it again
after each rebuild; signing with your own team avoids that.

## Thanks

KEF does not document the speakers' network interface. This app relies on what
[pykefcontrol](https://github.com/N0ciple/pykefcontrol) and
[go-kef-w2](https://github.com/hilli/go-kef-w2) worked out before it.

KEFbar is an independent project. It is not made or endorsed by KEF.

## License

[MIT](LICENSE)
