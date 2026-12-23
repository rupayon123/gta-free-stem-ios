<img align="right" src="GTAFreeSTEM/Assets.xcassets/AppIcon.appiconset/icon-120.png" width="76" height="76" alt="">

# GTA FREE STEM for iOS

Find free science, technology, engineering and math activities across the Greater Toronto Area. A family can look up a library workshop by age and city. A high school student can explore volunteer, co-op and mentorship opportunities. Open the provider’s page from a listing to check dates, eligibility and registration.

[Browse the website](https://gta-free-stem.pages.dev/) · [Android app](https://github.com/rupayon123/gta-free-stem-android) · [Website and public feed](https://github.com/rupayon123/gta-free-stem-opportunities)

## On iPhone

<table>
<tr><th width="50%">Home</th><th width="50%">Browse</th></tr>
<tr>
<td align="center"><a href="docs/showcase/ios-home-simulator-2026-11-26.png"><img src="docs/showcase/ios-home-simulator-2026-11-26.png" alt="Home showing the illustrated GTA FREE STEM logo, Browse all activities and four topics" width="300"></a><br>Start with a topic or browse all activities.</td>
<td align="center"><a href="docs/showcase/ios-browse-17e-simulator-2026-11-26.png"><img src="docs/showcase/ios-browse-17e-simulator-2026-11-26.png" alt="Pollinators search with a dated Brampton garden show and a provider link" width="300"></a><br>A search for pollinators finds the Brampton Horticultural Society’s Seedy Saturday and Garden Show.</td>
</tr>
<tr><th>Filters</th><th>Event details</th></tr>
<tr>
<td align="center"><a href="docs/showcase/ios-filters-17e-simulator-2026-11-26.png"><img src="docs/showcase/ios-filters-17e-simulator-2026-11-26.png" alt="Filters showing sort order, volunteer hours, co-op, mentorship, scholarships and a 25 km radius" width="300"></a><br>Choose school opportunities and a search radius, then save the filter for later.</td>
<td align="center"><a href="docs/showcase/ios-details-uhn-simulator-2026-11-26.png"><img src="docs/showcase/ios-details-uhn-simulator-2026-11-26.png" alt="University Health Network STEM Pathways neuroscience talk with its online schedule, program page, calendar and Save controls" width="300"></a><br>University Health Network STEM Pathways lists its online neuroscience talk. Open the program page for registration.</td>
</tr>
</table>

These four images were captured on November 26, 2026 in Toronto using iOS 27 simulators. They show development builds that predate TestFlight build 80. Event listings reflect the capture date. [Screenshot dates and sources](docs/showcase/README.md)

## Find an activity

1. **Search** for an interest, library or city. Use **Filters** to narrow the results by age, location or topic.
2. **Open a listing** for the date, age range and location. Follow the provider link to check whether registration is still open. Use the map for activities with a confirmed location.
3. **Save an activity** to revisit it on this device. The **High School** section brings student pathways together.

There’s no account to create. Saved activities and settings stay on your device. Nearby search asks for your location when you choose it. The app can show its saved catalogue offline. Check the feed date and confirm time-sensitive details with the provider.

## Get help

Use [Report an issue](https://rupayon-mission-control.rupayon123.chatgpt.site/report?project=gta-free-stem&source=ios) to send a private ticket. The Support and Settings links in this source open the same web form. The app passes only the project and platform. Your on-device profile, searches, location and saved activities stay out of the ticket.

The form needs an email for one-way updates, a summary and details. Your name and up to three screenshots are optional. Leave sensitive information and children's personal details out of the report. Keep the ticket number for later reference. Deleting the local app profile leaves separately submitted tickets intact.

## TestFlight availability

**Friends and Family** external testers currently receive **version 1.0 (build 79)** through their existing invitation.

**The owner’s internal preview** is **version 1.0 (build 80)**. In Alerts, you can opt in to newly listed free events, choose which saved filters should notify you, or use both. Each event appears once in the summary, with all the saved filters it matched. Build 80 also gives Browse results more room at large text sizes and improves translation of mixed-language listings. [Source for build 80](https://github.com/rupayon123/gta-free-stem-ios/commit/4290142ee1dfa802eb0073a14cf8b666c2b61186)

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
