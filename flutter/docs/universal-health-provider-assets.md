# Health connection provider artwork

This picker lists app-to-health-hub setup paths, not a direct vendor account integration. Artwork is shown as identifying the companion app; it does not imply endorsement. Use the original vendor colors and set aspect ratio to 1:1. Do not render the Apple Health artwork as the Android system hub. These copies are unmodified apart from downscaling.

| Artwork | Source |
|---|---|
| Apple Health | [Apple Design Resources: Apple Health Icon](https://developer.apple.com/design/resources/) and [HealthKit guidance](https://developer.apple.com/design/human-interface-guidelines/healthkit) |
| Android Health Connect | [Google Play listing](https://play.google.com/store/apps/details?id=com.google.android.apps.healthdata) and [UI guidance](https://developer.android.com/health-and-fitness/health-connect/ui/guidelines) |
| Oura | [Google Play listing](https://play.google.com/store/apps/details?id=com.ouraring.oura) |
| Google Health | [Google Play listing](https://play.google.com/store/apps/details?id=com.fitbit.FitbitMobile) |
| Garmin Connect | [Google Play listing](https://play.google.com/store/apps/details?id=com.garmin.android.apps.connectmobile) |
| Samsung Health | [Google Play listing](https://play.google.com/store/apps/details?id=com.sec.android.app.shealth) |

## Setup routes and limits

- Oura writes supported types to [Apple Health](https://support.ouraring.com/hc/en-us/articles/360025438734-Apple-Health-Integration) and [Health Connect](https://support.ouraring.com/hc/en-us/articles/10786105824531-Health-Connect-by-Android-Integration).
- Google Health can [write supported types to Apple Health](https://support.google.com/googlehealth/answer/17037331) for supported Fitbit hardware. Pixel Watch pairing is Android-only. For Android, sharing uses Health Connect.
- Garmin can write some types to [Apple Health](https://support.garmin.com/en-US/?faq=lK5FPB9iPF5PXFkIpFlFPA) and [Health Connect on Android 14+](https://support.garmin.com/en-US/?faq=JToBEy0jfe6pIygark2Ui5).
- Samsung documents [Galaxy Watch → Samsung Health → Health Connect](https://developer.samsung.com/health/health-connect-faq.html). Tabs currently offers no Galaxy Watch import route on iPhone.
- A vendor may export only some of Tabs' metrics. An app permission grant says nothing about whether this exact source sent recent records. Do not display detected status until the selected vendor is verified. No permissions or health reads on Skip.

These vendor-documented setup routes are not proof of a full live-device import through Tabs. Before releasing the picker, verify a recent sample can be read from each supported OS/vendor pairing, and test empty, denied, unsupported, partial, and fresh-data cases without using a real customer account.
