# TestFlight builds of WuTube (no Xcode needed)

WuTube is the display name; the code, targets and identifiers keep the upstream name Unwatched.

Everything builds in GitHub Actions:

- **tvOS build** (`.github/workflows/tvos-build.yml`) compiles the WuTube Apple TV app (target `UnwatchedTV`) unsigned on every push and pull request.
- **tvOS TestFlight** (`.github/workflows/tvos-testflight.yml`) archives, signs and uploads to TestFlight. You start it by hand from the Actions tab. The build number is the workflow's run number.

## Our identifiers

| What | Identifier |
| --- | --- |
| App bundle ID (tvOS; the iPhone app would share it later, as a universal app) | `com.lukesanabria.Unwatched` |
| Embedded framework | `com.lukesanabria.Unwatched.UnwatchedShared` |
| iCloud container | `iCloud.com.lukesanabria.Unwatched` |
| iCloud key-value store | `$(TeamIdentifierPrefix)com.lukesanabria.Unwatched` |
| App Group (iOS only, later) | `group.com.lukesanabria.Unwatched` |

## One-time setup by hand

The App Store Connect API can't create an app record or an API key, so these steps are done in the browser. The workflow registers the rest itself: signing certificate, provisioning profile, and the framework's App ID.

**A. App ID and iCloud container** at developer.apple.com > Account > Certificates, IDs & Profiles > Identifiers
1. Click **+** > **iCloud Containers** > Continue. Description `Unwatched`, identifier `iCloud.com.lukesanabria.Unwatched`. Click Continue, then Register.
2. Click **+** > **App IDs** > Continue > **App** > Continue.
3. Description `Unwatched`. Choose Bundle ID **Explicit** and enter `com.lukesanabria.Unwatched`.
4. Under Capabilities, tick **iCloud** (choose "Include CloudKit support") and **Push Notifications**. Click Continue, then Register.
5. Open the new App ID. Next to iCloud, click **Configure**, tick `iCloud.com.lukesanabria.Unwatched`, then Continue and Save.

**B. App record** at appstoreconnect.apple.com > Apps
1. Click **+** > **New App**.
2. Platform **tvOS**. Name: anything unused on the App Store, e.g. `WuTube`. (An existing record named `Unwatched TV (Private)` can be renamed at App Information > Name; the name on the device comes from the app itself.) Primary language English. Bundle ID `com.lukesanabria.Unwatched`. SKU `unwatched-tv`. User access: Full Access. Click Create.

**C. API key** at appstoreconnect.apple.com > Users and Access > Integrations > App Store Connect API
1. Under **Team Keys**, click **+** (the first time, click "Request Access" and accept).
2. Name `GitHub Actions`, Access **Admin**. Admin is required: automatic signing creates a cloud-managed distribution certificate, and only Admin keys may do that. Click Generate.
3. Copy the **Issuer ID** (above the list) and the key's **Key ID**. Click **Download** to get the `.p8` file. Apple only lets you download it once.

**D. Team ID** at developer.apple.com > Account > Membership details: copy **Team ID** (10 characters).

**E. GitHub secrets** at github.com/lukesanabria/Unwatched > Settings > Secrets and variables > Actions > New repository secret

| Secret | Value |
| --- | --- |
| `ASC_KEY_ID` | Key ID from C3 |
| `ASC_ISSUER_ID` | Issuer ID from C3 (a UUID) |
| `ASC_KEY_P8` | The whole text of the `.p8` file, including the `-----BEGIN PRIVATE KEY-----` and `-----END PRIVATE KEY-----` lines. Its base64 (`base64 -i AuthKey_XXXX.p8`) works too. |
| `APPLE_TEAM_ID` | Team ID from D |
| `YOUTUBE_API_KEY` | Optional; TV playback doesn't use it |

**F. Build**
1. github.com/lukesanabria/Unwatched > Actions > **tvOS TestFlight** > **Run workflow** > branch `main` > Run workflow.
2. Wait for it to finish (about 15 minutes), then 5 to 30 minutes for Apple to process the build.

**G. Testers** at appstoreconnect.apple.com > your app > TestFlight
1. The second person has to be on your App Store Connect team to be an *internal* tester (no review needed). Invite them at Users and Access > **+**, role **Developer** (or Marketing).
2. TestFlight > Internal Testing > **+** > group name `Family` > add both people. Turn on automatic distribution so every new build reaches them.
3. On each Apple TV, install **TestFlight** from the App Store, sign in with the invited Apple Account, and install WuTube.

## iCloud on TestFlight

TestFlight builds use the container's **production** CloudKit environment. A new container has no production schema until one is deployed from development, and that normally happens by running a development build from Xcode. Until then, iCloud sync between Apple TVs doesn't work; each TV keeps its data locally.

The app doesn't need it: search, subscriptions and the queue all run on the TV's local store, and iCloud sync is off by default. It can be turned on under Settings > iCloud Sync once a production schema exists; it takes effect the next time the app opens.
