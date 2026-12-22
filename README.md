# HelioNoop

![HelioNoop: your Helio Strap, without the cloud](docs/images/banner.svg)

An offline iPhone app for the **Amazfit Helio Strap**, in the spirit of [NOOP](https://github.com/ryanbr/noop). It talks to
the strap directly over Bluetooth, stores everything on the phone, and works out recovery, effort and sleep there. It has no
account or server, and the app makes no network connections.

> **Early version, not yet tried on a real strap.** The strap's protocol is tested against a simulated strap and two real
> recordings. Expect to find problems on first contact; *More › Strap › Connection log* shows what happened.

Not a medical device. Not made by, or connected to, Amazfit, Zepp Health, WHOOP or NOOP.

## Screenshots

Taken in the iPhone simulator with the app's made-up sample data.

| Today | Rest | Trends | Live heart rate |
|:---:|:---:|:---:|:---:|
| <img src="docs/screenshots/today.png" alt="Today" width="200"> | <img src="docs/screenshots/sleep.png" alt="Rest" width="200"> | <img src="docs/screenshots/trends.png" alt="Trends" width="200"> | <img src="docs/screenshots/live.png" alt="Live heart rate" width="200"> |

<details>
<summary>More screens</summary>

| Welcome | Effort | Breathe | Intervals |
|:---:|:---:|:---:|:---:|
| <img src="docs/screenshots/welcome.png" alt="Welcome" width="200"> | <img src="docs/screenshots/effort.png" alt="Effort" width="200"> | <img src="docs/screenshots/breathe.png" alt="Breathe" width="200"> | <img src="docs/screenshots/intervals.png" alt="Intervals" width="200"> |

| More | Alarms | Strap | Settings |
|:---:|:---:|:---:|:---:|
| <img src="docs/screenshots/more.png" alt="More" width="200"> | <img src="docs/screenshots/alarms.png" alt="Alarms" width="200"> | <img src="docs/screenshots/strap.png" alt="Strap" width="200"> | <img src="docs/screenshots/settings.png" alt="Settings" width="200"> |

</details>

## How it works

![The strap talks to the iPhone over Bluetooth. Data and scores stay on the phone.](docs/images/how-it-works.svg)

## What it does

- **Today**: Charge (recovery), Effort and Rest from 0 to 100, with the reasons behind them, plus steps, HRV and stress.
- **Rest**: stages, heart rate, HRV, breathing, skin temperature, blood oxygen, sleep debt and tonight's need.
- **Effort**: the day's heart rate, time in zones, training load, and the workouts the strap recorded.
- **Trends**: eleven measures over 14, 30 or 90 days.
- **Tools**: live heart rate with zones, paced breathing and interval timer with buzzes on the wrist, strap alarms, find my strap.
- **Your data**: CSV export, and delete everything.

Compared with NOOP, there is no Apple Health, AI coach, journal, importer for other apps, widget or Apple Watch app.

## Install it

You need a way to sign the app, because it isn't on the App Store.

**With a Mac:** install Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen), then run

```bash
xcodegen && open HelioNoop.xcodeproj
```

Choose your team under *Signing & Capabilities*, change the bundle identifier if Xcode says it's taken, and run it on your iPhone.

**Without a Mac:** open the latest successful run under this repository's *Actions* tab, download `HelioNoop-unsigned-ipa`,
unzip it, and install the `.ipa` with AltStore or SideStore. With a free Apple ID it has to be refreshed every 7 days.

The app needs iOS 17. To look around without a strap, choose *Look around with sample data*.

## Connect your strap

The strap only gives its data to apps that know its **auth key**, which it got when you paired it in Zepp.

1. Pair the strap in Zepp once, if you haven't, and let it update.
2. On a computer, get the key from your own Zepp account by following
   [Gadgetbridge's guide](https://gadgetbridge.org/basics/pairing/huami-xiaomi-server/). It's 32 letters and digits.
3. Close Zepp. The strap talks to one app at a time.
4. In HelioNoop, choose *Connect my strap* and paste the key.

Don't unpair or reset the strap in Zepp afterwards: that makes a new key. The key is stored in the iPhone's Keychain and is
all that's needed to read your strap, so don't share it.

**Without a key** you can still see live heart rate and zones. In Zepp, turn on *Device › Helio Strap › Health Monitoring ›
Heart Rate Push*, then choose *Use heart rate only*.

The strap keeps minute-by-minute data for under two days. The app syncs by itself while it's open or in the background, but
not after you swipe it away.

The app reads history, sets the strap's clock, plays vibrations and changes alarms. It never updates firmware, resets the strap
or deletes anything but the alarms you remove.

## How the scores work

![Charge: how recovered you are. Effort: how hard your day was. Rest: how well you slept.](docs/images/scores.svg)

They're this app's own estimates and won't match Zepp's or WHOOP's.

- **Charge** compares last night with your last 28: HRV (half the weight), resting heart rate, Rest, breathing and skin
  temperature. It needs five earlier nights. 67 and up is high; below 34 is low.
- **Effort** weights minutes in five heart-rate-reserve zones by 1 to 5, on a logarithmic scale.
- **Rest** combines duration against your goal, efficiency, deep and REM share, and regular bedtimes.
- **Training load** compares the last 7 days with the last 28.

The formulas are in [`Packages/HelioKit/Sources/HelioAnalytics`](Packages/HelioKit/Sources/HelioAnalytics).

## Work on it

- `Packages/HelioKit`: protocol, scores and storage, with no UI or Bluetooth. Tested on macOS and Linux:

  ```bash
  swift test --package-path Packages/HelioKit
  ```

- `App`: the SwiftUI app and the CoreBluetooth layer.
- `scripts/screenshots.sh`: runs the app on sample data in a simulator and photographs every screen.
  Running the *CI* workflow by hand on a branch other than `main` saves new ones to `docs/screenshots`.

Credits and licences of others' work are in [ATTRIBUTION.md](ATTRIBUTION.md).
