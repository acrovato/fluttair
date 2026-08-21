---
title: Privacy Policy
---

# Privacy Policy for FluttAir

**Last updated: 21 August 2026**

This Privacy Policy explains how the **FluttAir** application ("FluttAir", "the app",
"we", "us") handles information when you use it. FluttAir is a free, open-source VFR
(Visual Flight Rules) aeronautical moving-map and flight-companion application. The app's
Android package name (application ID) is `com.naresh.fluttair`.

We designed FluttAir to be **privacy-first and offline-first**. FluttAir does **not** have
user accounts, does **not** contain advertising, does **not** include third-party
analytics or tracking SDKs, and does **not** sell or share your personal information. The
overwhelming majority of the app's functionality runs entirely on your device.

If you have any questions about this policy, contact the developer at the address in the
[Contact](#contact) section below.

---

## 1. Summary (the short version)

- **Location** is accessed only while the app is in use, to show your position on the map
  and — when you explicitly start a recording — to record your flight track. It is
  processed on your device and stored **only on your device**. We never receive it.
- Recorded flights, cached weather/NOTAM data, and your settings are stored **locally on
  your device** and can be deleted from within the app at any time.
- FluttAir contacts a small number of **aviation data providers** (for charts, weather,
  and NOTAMs) only when needed. These requests may include an airport code you look up,
  but do **not** include your identity or your GPS position.
- FluttAir has **no ads, no analytics, no tracking, and no user accounts**.
- We do **not** sell your data and we do **not** share it with data brokers.

---

## 2. Information the app accesses

### 2.1 Location data (precise and approximate)

**Permissions:** `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION`

FluttAir uses your device location to:

- display your current position and heading on the moving map;
- keep the map centred on you when GPS-follow is enabled;
- **record a flight track** (latitude, longitude, altitude, speed, and timestamps) **only
  while you have explicitly started a recording** using the record button.

**How it is handled:**

- Location is accessed **only while the app is open and in use** ("while-in-use"). FluttAir
  does not request background-location permission and does not track your location when the
  app is not in the foreground.
- Location data is processed **on your device**. Your position and recorded tracks are
  **never transmitted to the developer or to any third party.**
- Recorded flight tracks are saved **locally** on your device (in the app's private
  storage) so you can replay, review, and export them. You can delete individual
  recordings, or clear all recordings, from within the app.

You may deny or revoke the location permission at any time in your device settings; the map
and data-browsing features will continue to work, but live positioning and flight recording
will be unavailable.

### 2.2 Foreground service & notifications

**Permissions:** `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `POST_NOTIFICATIONS`

When you download aeronautical chart data, FluttAir may run a short-lived **foreground
service** and display a notification so the download can complete reliably. These
notifications contain only a generic status message (e.g. "Downloading map data"). No
personal data is included in notifications, and none is transmitted as part of this
process beyond the chart-download request described in Section 3.

### 2.3 Internet access

**Permission:** `INTERNET`

Internet access is used solely to download aeronautical data (charts, weather, NOTAMs,
obstacles) from the third-party providers listed in Section 3. FluttAir does not use the
network for advertising, analytics, or any form of user tracking.

---

## 3. Information shared with third-party data providers

FluttAir retrieves aeronautical data on demand from the following independent providers.
These requests are made **only when you use the relevant feature** (for example, tapping an
airport to view its weather, or downloading a country's chart). We do not control these
third parties; their handling of any request data is governed by their own policies.

| Provider | Purpose | What is sent |
|----------|---------|--------------|
| **OpenFlightMaps** (`openflightmaps.org`) | Download raster aeronautical charts and navigation data | A standard web request for the chart/data file. No personal data or location is sent. |
| **aviationweather.gov** (NOAA / US Aviation Weather Center) | METAR / TAF weather (default, no key required) | The **ICAO airport code** you request weather for. |
| **notac.aero** | METAR / TAF weather (optional, if you provide a token) | The **ICAO airport code** you request weather for, plus the access **token you enter** (sent as an authorization header to that provider). |
| **flybrief.app** | NOTAMs and obstacle data | A request for a **country's** NOTAM/obstacle file. No personal data or location is sent. |

Important points:

- These requests contain the **airport or country code you are looking up** — not your
  name, device identifiers, account, or GPS coordinates.
- Your **precise GPS position is never sent** to any of these providers.
- Standard internet requests necessarily expose your device's IP address to the server you
  contact (this is inherent to how the internet works); FluttAir does not add any
  additional identifying information.
- The **notac.aero token** is an optional credential that **you choose to enter**. It is
  stored locally on your device (see Section 4) and is transmitted only to notac.aero to
  authenticate your own weather requests. It is never sent anywhere else and is never
  transmitted to the developer.

---

## 4. Data stored on your device

The following are stored **locally on your device only** and are never uploaded to us:

- **Recorded flight tracks** (position, altitude, speed, time) and any GPX files you
  export.
- **Cached weather and NOTAM/obstacle data** for airports/countries you have viewed.
- **Downloaded chart files** (`.mbtiles`) for countries you have chosen.
- **App settings and preferences** (e.g. theme, units, default map, GPS refresh rate, and
  the optional notac.aero token).

You remain in control of this data:

- Recorded flights can be deleted individually or all at once ("Clear recorded flights").
- Cached weather and NOTAM data can be cleared ("Clear weather data" / "Clear NOTAM data").
- All app data — including any stored token, settings, and downloads — is removed if you
  clear the app's storage or uninstall the app.

---

## 5. What we do NOT do

- We do **not** collect, transmit, or store your personal data on any server we control
  (FluttAir has no backend server for user data).
- We do **not** use advertising or advertising identifiers.
- We do **not** include third-party analytics, crash-reporting, or tracking SDKs.
- We do **not** require you to create an account or sign in.
- We do **not** sell or rent your data, and we do **not** share it with data brokers.
- We do **not** access your contacts, photos, microphone, camera, SMS, call logs, or other
  sensitive data.

---

## 6. Children's privacy

FluttAir is a general-purpose aviation utility intended for pilots and aviation
enthusiasts. It is **not directed to children under 13** (or the equivalent minimum age in
your jurisdiction). We do not knowingly collect personal information from children. Because
FluttAir does not collect personal data on a server, there is nothing for us to review or
delete; if you believe a child has used the app and you wish to remove locally stored data,
simply clear the app's storage or uninstall it.

---

## 7. Data security

Because FluttAir keeps your data **on your device**, the primary protection for that data
is your device's own security (screen lock, encryption, and OS sandboxing). Data stored by
the app resides in the app's private storage area. Network requests to the third-party data
providers are made over encrypted **HTTPS** connections.

No method of electronic storage or transmission is 100% secure, and we cannot guarantee
absolute security, but we have designed the app to minimize the data at risk by not
collecting or centralizing personal information.

---

## 8. Your rights and choices

- **Location:** grant, deny, or revoke the location permission at any time in your device
  settings.
- **Local data:** view, export (GPX), or delete your recorded flights and cached data from
  within the app; uninstalling removes everything.
- **Optional token:** you may add or remove the notac.aero token at any time in Settings.

Depending on where you live, you may have rights under laws such as the EU/UK GDPR or the
California Consumer Privacy Act (CCPA). Because we do not collect or hold your personal data
on our own systems, most such requests (access, deletion, portability) are satisfied
directly by your control over the data on your device. If you have questions, contact us
using the details below.

---

## 9. Third-party services

This policy covers only the FluttAir app itself. The third-party aeronautical data
providers listed in Section 3 are independent services with their own privacy practices.
We encourage you to review their policies:

- OpenFlightMaps — https://www.openflightmaps.org/
- Aviation Weather Center (NOAA) — https://aviationweather.gov/
- notac.aero — https://notac.aero/
- flybrief.app — https://flybrief.app/

---

## 10. Changes to this policy

We may update this Privacy Policy from time to time — for example, to reflect new features
or legal requirements. When we do, we will update the "Last updated" date at the top of
this document and publish the revised policy in the app's public repository. Material
changes will be reflected in the app's store listing. Your continued use of the app after
an update constitutes acceptance of the revised policy.

---

## 11. Contact

If you have questions or concerns about this Privacy Policy or FluttAir's data practices,
please contact the developer:

- **Developer:** Naresh (FluttAir maintainer)
- **Email:** naresh.mehta@gmail.com
- **Project repository:** https://github.com/wolverine2k/fluttair
- **Contact:** Email us at the address above, or open an issue at the
  repository's issue tracker.

---

<sub>FluttAir is free and open-source software provided for situational awareness only. It is
not certified for navigation. Always fly with current official charts and briefings.</sub>
