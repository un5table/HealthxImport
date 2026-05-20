# HealthxImport

> 🚧 **Under active development — App Store release coming soon.**
> Star or watch this repo to be notified when it drops.

**Free, private, unlimited Fitbit → Apple Health importer for iOS.**

Import your complete Fitbit history — steps, heart rate, sleep, workouts, weight, SpO2, HRV, and more — directly into Apple Health. No subscription. No server. Your data never leaves your device.

---

## Why this exists

Every other Fitbit importer on the App Store paywalls historical data behind a subscription. HealthxImport is free and open source, forever.

## What gets imported

| Data type | Source |
|-----------|--------|
| Steps | Per-minute JSON → hourly buckets |
| Active calories | Per-minute JSON → daily buckets |
| Walking + running distance | Per-minute JSON → daily buckets |
| Heart rate | Per-minute JSON → 5-min samples |
| Resting heart rate | Daily JSON |
| Sleep stages | Session JSON (core, deep, REM, awake, in-bed) |
| Weight, BMI, body fat | Daily JSON |
| Workouts | Exercise JSON (23 activity types) |
| Blood oxygen (SpO2) | Daily CSV |
| Heart rate variability (HRV) | Daily CSV |

## How to use

1. Request your Fitbit data export via [Google Takeout](https://takeout.google.com) — select only **Fitbit**
2. Download the ZIP (keep it zipped — don't unzip)
3. Transfer the ZIP to your iPhone (AirDrop, iCloud Drive, etc.)
4. Open HealthxImport, tap **Select Fitbit Export ZIP**, and pick the file
5. Approve the Health permission prompt
6. Wait for the import to complete (a large export can take several minutes)

## Privacy

- All processing happens entirely on your device
- No analytics, no network requests, no accounts
- The app only *writes* to Apple Health — it never reads your existing data

## Requirements

- iOS 17+
- Apple Health (not available on iPad without iPhone paired)

## Building from source

```bash
git clone https://github.com/saulmc/HealthxImport.git
cd HealthxImport
open HealthxImport.xcodeproj
```

Requires Xcode 16+ and a free Apple Developer account to run on device.

## Contributing

Issues and pull requests welcome. If your Fitbit export has a data type not listed above, open an issue with a sample JSON snippet and I'll add support.

## License

MIT
