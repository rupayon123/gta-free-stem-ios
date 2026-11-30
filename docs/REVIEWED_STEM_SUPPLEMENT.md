# Reviewed STEM listings in iOS

The app combines the validated publisher catalogue with app-authored listings in [reviewed-stem-events.json](../GTAFreeSTEM/Resources/reviewed-stem-events.json). Search, the regional filters, and saved-filter matching use the combined records. The publisher file, validation, freshness timestamp, and translation digest still refer to the publisher data. Publisher listings take precedence when IDs or source pages overlap. Publisher restrictions on listing IDs also apply to the supplement.

Home adds searches for organizations with current reviewed events and links to the Ontario Science Centre and Toronto Zoo’s at-home resources. Browse retains its normal date order. Listing details link to the organizer.

Program source defaults to All. Narrowing to Libraries only or Beyond libraries uses reviewed publisher hosts. For joint programs, the official source of the listing decides its scope. A library venue alone leaves an independently published program in Beyond libraries. Unclassified publishers stay in All. The chosen scope applies to the same results in List and Map. Map pins still require verified venue coordinates. Reset returns to All, and saved filters and the last hunt retain the source choice.

## Baseline on November 26, 2026

Counts use 1 p.m. Toronto time with the default date sort and no search or filters. The fetched file matches the publisher's Git blob at commit `245d3808cde9b0dae57054ff4a9081b300b59db8`.

| Catalogue | Raw listings | Libraries in raw listings | Default Browse before | Default Browse with supplement |
| --- | ---: | ---: | ---: | ---: |
| iOS bundled, November 10 | 2,198 | 2,196 | 1,724 | 1,734 |
| App's fetched v2, November 20 | 2,049 | 2,047 | 1,888 | 1,898 |

Both inputs declared all the rows active and free. The dates on both non-library entries had passed, so all visible results and the first 30 by date came from library sources. The supplement preserves the relative order and counts of those library results.

## Organizer checks

| Organizer | Verified scope | Source |
| --- | --- | --- |
| Royal Ontario Museum | December 15, Toronto. Advance free reservation for general galleries. Special exhibitions have a separate charge. | [Program](https://www.rom.on.ca/whats-on/special-programs/third-tuesday-nights-free), [December hours](https://www.rom.on.ca/operating-hours?month=2026-12) |
| UHN STEM Pathways | Three dated, free virtual events for grades 7–12 and undergraduate or college students. Each event page provides individual registration. December 15 time follows the individual event and calendar over inconsistent promotional copy. | [Schedule and free policy](https://uhnstempathways.ca/upcoming), [December 7](https://uhnstempathways.ca/upcoming/rehab-sciences), [December 15](https://uhnstempathways.ca/upcoming/investigatingdisease), [January 13](https://uhnstempathways.ca/upcoming/neuroscience27) |
| RASC Toronto Centre | December 2 at York University with a livestream, free and no registration. December 11 in Richmond Hill, free with registration and a telescope. Under 16s require a registered adult. | [Astronomy Night](https://rascto.ca/events/recreational-astronomy-night-december-2-2026), [Telescope workshop](https://rascto.ca/events/rhddo-how-use-your-telescope-december-2026) |
| High Park Nature Centre | December 1 in Toronto. Free with advance registration. The event page gives no numeric audience age. | [Turtle Population Study Insights](https://highparknaturecentre.com/event/turtle-population-study-insights-fa26/) |
| BioTroopers | December 6 in Burlington follows the organizer's weekly Sunday schedule, 10:30–11:30 a.m. Free RSVP for each child and limited capacity. The organizer's calendar determines availability. | [Sunday Science Open Lab](https://www.biotroopers.com/workshops/sunday-open-lab) |
| Toronto and Region Conservation Authority | December 12 in Scarborough. Beginner winter birding and community science for ages 6 and up, with a free reservation. | [Winter Birding and Community Science](https://calendar.trca.ca/event/whos-in-the-meadoway-winter-birding-and-community-science/) |
| University of Toronto Engineering Outreach | Blueprint applications are due March 29, 2027. The selective program is for Black students in Grade 10 or 11 who are Canadian citizens or permanent residents. The July 5–30 session and follow-up have no tuition. Travel, meals and accommodations are separate. | [Blueprint](https://outreach.engineering.utoronto.ca/blueprint/) |
| Toronto Zoo | Great Lakes resources are available online. The complimentary visit pilot requires a teacher booking through an eligible school board. The Rain Barrel submission page did not state an entry fee explicitly and gave a different deadline from the events index. | [Great Lakes resources](https://www.torontozoo.com/greatlakes), [School booking rules](https://www.torontozoo.com/TCDSB), [Rain Barrel project](https://www.torontozoo.com/rainbarrel) |
| Ontario Science Centre | The at-home guides are resources. The dated Pride in STEM event had ended and Maker Mornings charges admission. | [Science at Home](https://www.ontariosciencecentre.ca/science-at-home), [Pop-Ups + Events](https://www.ontariosciencecentre.ca/whats-on/pop-ups-plus-events), [Maker Mornings](https://www.ontariosciencecentre.ca/kids-programs/maker-mornings) |
| York Lassonde k2i academy | The work-integrated learning page describes paid, selective Grade 11–12 placements through participating school boards. No current intake date is given on the program page. | [Work-integrated learning](https://lassonde.yorku.ca/k2i/programs/work-integrated-learning/) |

## February 10, 2027 refresh

Six upcoming listings were checked against organizer schedules across Toronto, York, Peel, Halton, and Durham. The existing Blueprint deadline also remains upcoming. The earlier rows stay in the bundle and automatically age out of Browse.

| Date and region | Free activity and access | Evidence |
| --- | --- | --- |
| February 21, Halton | BioTroopers Sunday Science Open Lab in Burlington. Free, with a separate RSVP for each child. The date follows the organizer's weekly schedule. Availability is limited and the page does not give a numeric age range for this session. | [Organizer schedule and RSVP](https://www.biotroopers.com/workshops/sunday-open-lab) |
| March 8, York | David Dunlap Observatory Makerspace Open House. Free tour for adults 18 and older with advance registration. Equipment use requires membership. The date follows the city's second-Monday schedule. | [City program and registration](https://www.richmondhill.ca/en/learn-more/ddo-programs.aspx), [Venue coordinates](https://rascto.ca/about-us/david-dunlap-observatory) |
| March 12–14, Durham | FIRST Robotics district competition in Oshawa. Free to watch from the stands. The dates include the competition weekend, so check the event page for public match times. | [Official FIRST event](https://frc-events.firstinspires.org/2027/ONOSH), [Admissions and venue from a participating team](https://2702rebels.com/events/) |
| March 13, Peel | Seedy Saturday in Brampton. Free admission, with adult accompaniment in the Kids' Zone. Optional purchases are available. | [Society calendar](https://www.bramptonhort.org/index.php/events/), [2027 event submission](https://seeds.ca/events/), [Venue](https://www1.brampton.ca/EN/residents/Recreation/Community-Centres/Pages/Century-Gardens.aspx), [Venue coordinates, figure 4](https://www.hrpub.org/download/20150730/CSIT1-13504006.pdf) |
| March 21, Toronto | Downsview Park World Water Day walk. Free registration, under-16s must attend with an adult, and a French session can be requested ahead. | [Program and sign-up](https://downsviewpark.ca/things-to-do/nature-connection), [Organizer's dated registration](https://www.eventbrite.ca/e/nature-connection-connexion-nature-tickets-2005050883166) |
| March 23, Toronto | ROM Third Tuesday Nights Free. The March calendar lists March 23 as the free evening. A reserved free ticket is required, and special exhibitions cost extra. | [March opening hours](https://www.rom.on.ca/operating-hours?month=2027-03), [Free ticket details](https://www.rom.on.ca/whats-on/special-programs/third-tuesday-nights-free), [Museum's directions and map](https://www.rom.on.ca/visit/location-parking) |

The Map can show the confirmed ROM, Century Gardens, and David Dunlap Observatory venues. The older Curran Hall listing has the coordinates of the community centre at 277 Orton Park Road from [Toronto's recreation facility data](https://open.toronto.ca/dataset/parks-and-recreation-facilities/). It still expires on its original date.

The Durham Regional Science Fair lists an entry fee for competing. The Oshawa Museum wetland talk lists required registration but had yet to provide a registration link or price. Both remain outside the supplement pending evidence of a free public option.

## Adding the next listing

1. Verify the event on the organizer’s page. Check the date and Toronto time, cost including admission, location or online access, audience, who can register, and where to register.
2. Add an original factual summary, a stable unique ID, the official event link, and an end date. Keep the organization and region consistent with the filter values. Use `age eligibility by provider` when eligibility is by grade or no numeric bounds are given. Include the stated audience in the description. Add map coordinates only after verifying the venue.
3. Run the two `testReviewedSupplement` tests in the `GTAFreeSTEM` scheme. Search for `Royal Ontario Museum`, `UHN` in High School activities, and `BioTroopers` with the Halton filter. Check Program source in the Filter sheet and confirm Reset restores All. Verify the published restriction and expiry cases.
4. Recheck upcoming entries before packaging a build. Ended entries age out by their dates. Update the bundled list when providers add, change, or cancel events.

This iOS supplement is reviewed manually. Its additions are included in the app bundle. Moving it to automatic publication requires a separately validated feed version for app compatibility.
