<img align="right" src="GTAFreeSTEM/Assets.xcassets/AppIcon.appiconset/icon-120.png" width="76" height="76" alt="">

# GTA FREE STEM for iOS

Find free science, technology, engineering and math activities across the Greater Toronto Area. A family can look up a library workshop by age and city. A high school student can explore volunteer, co-op and mentorship opportunities. Open the provider’s page from a listing to check dates, eligibility and registration.

[Browse the website](https://gta-free-stem.pages.dev/) · [Android app](https://github.com/rupayon123/gta-free-stem-android) · [Website and public feed](https://github.com/rupayon123/gta-free-stem-opportunities)

## On iPhone

<table>
<tr><th width="50%">Home</th><th width="50%">Browse</th></tr>
<tr><td align="center"><a href="docs/showcase/ios-home-simulator-2026-11-26.png"><img src="docs/showcase/ios-home-simulator-2026-11-26.png" alt="Home showing the illustrated GTA FREE STEM logo, Browse all activities and four topics" width="300"></a></td><td align="center"><a href="docs/showcase/ios-browse-17e-simulator-2026-11-26.png"><img src="docs/showcase/ios-browse-17e-simulator-2026-11-26.png" alt="Browse on iPhone 17e showing the Pollinators search and a Brampton garden show with its date and provider link" width="300"></a></td></tr>
</table>

Both images were captured on November 26, 2026 in Toronto using iOS 27 simulators. They show two development candidates that preceded pull request #13. [Screenshot dates and sources](docs/showcase/README.md)

## Find an activity

1. **Search** for an interest, library or city. Use **Filters** to narrow the results by age, location or topic.
2. **Open a listing** for the date, age range and location. Follow the provider link to check whether registration is still open. Use the map for activities with a confirmed location.
3. **Save an activity** to revisit it on this device. The **High School** section brings student pathways together.

There’s no account to create. Saved activities and settings stay on your device. Nearby search asks for your location when you choose it. The app can show its saved catalogue offline. Check the feed date and confirm time-sensitive details with the provider.

## TestFlight and the next beta

**Version 1.0 (build 79)** is the current internal TestFlight build. The next candidate adds optional alerts for newly listed free events and for events matching a saved filter. When an event matches more than one filter, the summary lists it once with every matching filter name. The candidate also gives results more room at large text sizes and improves translation of mixed-language listings. [Candidate pull request #13](https://github.com/rupayon123/gta-free-stem-ios/pull/13)

Existing testers can find installation instructions and the physical-device checks in the [TestFlight guide](docs/TESTFLIGHT.md) and [device signoff guide](docs/TESTFLIGHT_REAL_DEVICE_SIGNOFF.md). The public App Store release is in preparation. [Release runbook](docs/PUBLIC_RELEASE_RUNBOOK.md)

## Run locally

Open `GTAFreeSTEM.xcodeproj` in Xcode, choose the `GTAFreeSTEM` scheme and run on an iOS 17 or later simulator or device. The project includes iPad, Mac Catalyst and an Apple Watch companion. XcodeGen is optional.

For a command-line build or test, substitute an iPhone simulator installed on your Mac.

```bash
xcodebuild build -project GTAFreeSTEM.xcodeproj -scheme GTAFreeSTEM -destination 'platform=iOS Simulator,name=iPhone 17'
xcodebuild test -project GTAFreeSTEM.xcodeproj -scheme GTAFreeSTEM -destination 'platform=iOS Simulator,name=iPhone 17'
```

## Contributing

Accessibility feedback, translation improvements and device test reports are welcome. The app lives in [GTAFreeSTEM](GTAFreeSTEM), the watch companion in [GTAFreeSTEMWatch](GTAFreeSTEMWatch) and tests in [GTAFreeSTEMTests](GTAFreeSTEMTests).

[Contributing guide](CONTRIBUTING.md) · [Localization guide](docs/LOCALIZATION.md) · [Code of conduct](CODE_OF_CONDUCT.md) · [Security policy](SECURITY.md)

## License

The app source and documentation use the [MIT License](LICENSE). Program descriptions, names and other third-party materials belong to their respective owners.
