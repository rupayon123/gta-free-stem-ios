# Screenshot provenance

## December iPhone gallery

Captured December 23, 2026, on an iPhone 18 Pro simulator running iOS 27. The local Debug build used [the iPhone app source at `cc3cb11`](https://github.com/rupayon123/gta-free-stem-ios/tree/cc3cb11a5fb78252288cefcd27b3419e7d64c094) with Watch app embedding disabled for this simulator build. Home shows the December 22 public live feed, while Opportunities and High School show the same feed from the app cache. The published JPEGs are resized from the 1206 × 2622 simulator PNGs.

| Image | Screen | Original PNG SHA-256 |
| --- | --- | --- |
| [Home](2026-12-23-ios/home.jpg) | Search, High School, and live feed status. | `808b2cab132e4c495f567b65ec639a8174d3cf3c870ce049b812bcf9dd5d8072` |
| [Browse](2026-12-23-ios/browse.jpg) | Library search, filters, and list and map controls. | `e9712e74a8eb823fe6bf9f4abf148a71074d96db155b11a464d9ac59b4b1519b` |
| [High School](2026-12-23-ios/high-school.jpg) | Volunteer hours, co-op, and mentorship categories. | `5e7956ec21e5bcad32acdd1a321b1d122da82172bd62811c834c1e3da444c491` |
| [Support](2026-12-23-ios/support.jpg) | Support site, privacy policy, and terms. | `0f0760505699b698184e5599f9a0594a1c06fbb75e11b6ea3ba900a8bfaa6999` |

## November iPhone gallery

The four gallery images are original full-resolution PNGs from local iOS 27 simulator builds. They were captured on the evening of November 26, 2026 in Toronto (November 27 UTC), before the owner’s internal TestFlight build 80. [Current TestFlight availability](../../README.md#testflight-availability)

| Image | Simulator and content | Installed executable SHA-256 | Original PNG SHA-256 |
| --- | --- | --- | --- |
| [Home](ios-home-simulator-2026-11-26.png) | 1206 × 2622, simulator model `iPhone19,2`. The launch animation has finished. The illustrated masthead, Browse action, topic tiles and five tabs are visible. | `61b225bce641dec4755764e75cc679cc2ff2d2ff730f001bc89a5aa40e1eebcb` | `4979ed33aa100cb024e2fd4af5bb0f7a06d57c092c535603e594b658c8b732db` |
| [Browse](ios-browse-17e-simulator-2026-11-26.png) | 1170 × 2532, iPhone 17e, standard text. A Pollinators search in Peel shows the Brampton Horticultural Society’s Seedy Saturday and Garden Show, its date and its source link. | `9887bbe7d1fddb31bfcea9f616cbe074b882a2842a2c7655ba77ce35f1028908` | `de66957a7afcacba081859e4103610da12d4d3c5c8c250daf4a2ed628aac33fa` |
| [Filters](ios-filters-17e-simulator-2026-11-26.png) | 1170 × 2532, iPhone 17e, standard text. The sort and school options appear above the distance slider, set to 25 km. | `61b225bce641dec4755764e75cc679cc2ff2d2ff730f001bc89a5aa40e1eebcb` | `78bd46b6e5eca970d26bc12aaf87241821110186deea62c48cc7dbb12ba1ad75` |
| [Event details](ios-details-uhn-simulator-2026-11-26.png) | 1206 × 2622, iPhone 18 Pro. University Health Network STEM Pathways’ *STEM Talks: Neuroscience* listing shows the online schedule, intended audience, program page and Save action. | The attachment manifest identifies the capture and omits the executable digest. | `55272b80b206ae9dbf13f9ee22f5d5081965b62e421cfba198b0f4d1c09c198a` |

The Details capture was recorded at 9:51 p.m. Toronto time by `HighSchoolJourneys/test24ReviewedOrganizerShortcutFindsDatedVirtualEvent()`. [UHN STEM Pathways event page](https://uhnstempathways.ca/upcoming/neuroscience27)

## October and September archive

`ios-home-simulator-2026-10-25.jpg` is an unretouched normal-runtime iPhone simulator capture from October 25, 2026 at commit `a6b1a54deeefe1dfbb0aa28cda444e45dd605153`. Its capture receipt recorded 1,882 visible opportunities from the public live feed, last checked October 25. This is simulator evidence, not a physical-device or build 14 capture.

`ios-browse-simulator-2026-10-27.jpg` is an unretouched normal-runtime iPhone 17 Pro simulator capture on iOS 26.5, using the same app source. The 20-second frame showed 1,856 public-feed listings, a Toronto Public Library activity, search, filters, and list/map controls. The [QA run](https://github.com/rupayon123/gta-free-stem-ios/actions/runs/40457611817) and local capture receipt also record matching interactive frames at 40 and 60 seconds. This does not establish physical-device or build 14 performance.

An earlier eight-second normal Browse attempt at this commit was **not accepted**: it still showed the “preparing opportunities” loader at 38%. It is intentionally absent from the gallery. The later accepted 20-second frame does not by itself resolve the startup latency question.

The older `home.png`, `search.png`, `hs-search.png`, and `profile.png` are archived September 11, 2026 captures from an installed iOS 1.0 (12) simulator build on iOS 26.5. They used an August 20 offline backup; the installed build's source revision was not established. High School search had no matches, and Profile showed local guest settings. These are not current release evidence.
