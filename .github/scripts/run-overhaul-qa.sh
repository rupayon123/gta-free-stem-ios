#!/bin/bash
set -euo pipefail

xcodebuild -version
device=$(xcrun simctl create "GTA Hosted QA" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-26-5)
xcrun simctl list devices "$device"
# Set before Simulator starts so XCTest can interact with the software keyboard.
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
xcrun simctl bootstatus "$device" -b
open -a "$DEVELOPER_DIR/Applications/Simulator.app" --args -CurrentDeviceUDID "$device"
xcrun simctl ui "$device" appearance "$APPEARANCE"
size=$TEXT_SIZE
if [[ "$size" == units ]]; then size=large; fi
xcrun simctl ui "$device" content_size "$size"
verify_ui() {
  local option=$1 value=$2 actual
  actual=$(xcrun simctl ui "$device" "$option")
  printf '%s = %s\n' "$option" "$actual"
  [[ "${actual##*: }" == "$value" ]]
}
verify_ui appearance "$APPEARANCE"
verify_ui content_size "$size"

if [[ "$TEXT_SIZE" == units ]]; then
  scheme=GTAFreeSTEM
  tests=(
    GTAFreeSTEMTests/APIClientTests/testMarkhamMixedTitleAndBodyKeepEnglishAndRequestTraditionalChinese
    GTAFreeSTEMTests/APIClientTests/testMixedFieldPublishesOnlyAfterAllSourceLanguagesSucceed
    GTAFreeSTEMTests/APIClientTests/testLongSingleLanguageDescriptionStillTranslatesAfterBoundedDetection
    GTAFreeSTEMTests/APIClientTests/testNotificationTapRetainsLatestSummaryUntilHandled
    GTAFreeSTEMTests/OpportunityStoreTests/testGeneralAndOverlappingSavedAlertsDeliverOneNamedDigestOutsideBrowse
    GTAFreeSTEMTests/OpportunityStoreTests/testFullGeneralDigestIncludesLateSavedMatchAndDefersRemainingEvents
    GTAFreeSTEMTests/OpportunityStoreTests/testDeniedGeneralAlertsAndPartialOrOfflineRefreshPreserveDeliveryState
    GTAFreeSTEMTests/OpportunityStoreTests/testSavedFilterAlertsMatchIndependentlyRetryAndDeduplicateAcrossRelaunch
    GTAFreeSTEMTests/OpportunityStoreTests/testSavedFilterAlertsWaitForQuietHealthyBaselineAndDoNotNotifyOnFetchFailure
  )
else
  scheme=GTAHighSchoolUIQA
  tests=(
    GTAFreeSTEMUITests/HighSchoolJourneys/test10BottomContentRemainsAboveNavigation
    GTAFreeSTEMUITests/HighSchoolJourneys/test12AlertPreferencesOpenWithoutPermissionPromptInLightAndDarkRTL
    GTAFreeSTEMUITests/HighSchoolJourneys/test12SystemSizeAlertPreferences
    GTAFreeSTEMUITests/HighSchoolJourneys/test26BrowseSoftwareKeyboardAndFooterClearance
    GTAFreeSTEMUITests/HighSchoolJourneys/test27EventAlertSummaryShowsOverlapOnceAndOpensDetails
  )
fi

options=()
for test in "${tests[@]}"; do options+=("-only-testing:$test"); done
result="$RUNNER_TEMP/overhaul.xcresult"
xcodebuild test -project GTAFreeSTEM.xcodeproj -scheme "$scheme" -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -destination-timeout 90 \
  -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 \
  -derivedDataPath "$RUNNER_TEMP/overhaul-derived" -resultBundlePath "$result" \
  GTA_RELEASE_SOURCE_COMMIT="$APP_SHA" ONLY_ACTIVE_ARCH=YES "${options[@]}"
python3 docs/scripts/verify-hosted-test-results.py --result-bundle "$result" "${tests[@]}"
verify_ui appearance "$APPEARANCE"
verify_ui content_size "$size"
app=$(xcrun simctl get_app_container "$device" com.rupayonhaldar.gtafreestem app)
for file in GTAFreeSTEM GTAFreeSTEM.debug.dylib; do
  if [[ -f "$app/$file" ]]; then shasum -a 256 "$app/$file"; fi
done
