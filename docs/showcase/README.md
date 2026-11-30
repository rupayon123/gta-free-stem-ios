# Screenshot provenance

## November iPhone gallery

The Home and Browse images are the original full-resolution PNGs from two local iOS 27 simulator builds. Both were captured on the evening of November 26, 2026 in Toronto (November 27 UTC), before pull request #13. TestFlight build 79 has a separate release record.

| Image | Simulator and content | Installed executable SHA-256 | Original PNG SHA-256 |
| --- | --- | --- | --- |
| [Home](ios-home-simulator-2026-11-26.png) | 1206 × 2622, simulator model `iPhone19,2`. The launch animation has finished. The illustrated masthead, Browse action, topic tiles and five tabs are visible. | `61b225bce641dec4755764e75cc679cc2ff2d2ff730f001bc89a5aa40e1eebcb` | `4979ed33aa100cb024e2fd4af5bb0f7a06d57c092c535603e594b658c8b732db` |
| [Browse](ios-browse-17e-simulator-2026-11-26.png) | 1170 × 2532, iPhone 17e, standard text. A Pollinators search in Peel shows the Brampton Horticultural Society’s Seedy Saturday and Garden Show, its date and its source link. | `9887bbe7d1fddb31bfcea9f616cbe074b882a2842a2c7655ba77ce35f1028908` | `de66957a7afcacba081859e4103610da12d4d3c5c8c250daf4a2ed628aac33fa` |

## October and September archive

`ios-home-simulator-2026-10-25.jpg` is an unretouched normal-runtime iPhone simulator capture from October 25, 2026 at commit `a6b1a54deeefe1dfbb0aa28cda444e45dd605153`. Its capture receipt recorded 1,882 visible opportunities from the public live feed, last checked October 25. This is simulator evidence, not a physical-device or build 14 capture.

`ios-browse-simulator-2026-10-27.jpg` is an unretouched normal-runtime iPhone 17 Pro simulator capture on iOS 26.5, using the same app source. The 20-second frame showed 1,856 public-feed listings, a Toronto Public Library activity, search, filters, and list/map controls. The [QA run](https://github.com/rupayon123/gta-free-stem-ios/actions/runs/40457611817) and local capture receipt also record matching interactive frames at 40 and 60 seconds. This does not establish physical-device or build 14 performance.

An earlier eight-second normal Browse attempt at this commit was **not accepted**: it still showed the “preparing opportunities” loader at 38%. It is intentionally absent from the gallery. The later accepted 20-second frame does not by itself resolve the startup latency question.

The older `home.png`, `search.png`, `hs-search.png`, and `profile.png` are archived September 11, 2026 captures from an installed iOS 1.0 (12) simulator build on iOS 26.5. They used an August 20 offline backup; the installed build's source revision was not established. High School search had no matches, and Profile showed local guest settings. These are not current release evidence.
