# TestFlight builds of WuTube (no Xcode needed)

WuTube is the display name; the code, targets and identifiers keep the upstream name Unwatched.

Everything builds in GitHub Actions:

- **tvOS build** (`.github/workflows/tvos-build.yml`) compiles the WuTube Apple TV app (target `UnwatchedTV`) unsigned on every push and pull request.
- **tvOS TestFlight** (`.github/workflows/tvos-testflight.yml`) archives, signs and uploads to TestFlight. You start it by hand from the Actions tab. It runs on GitHub's `macos-26-intel` image (Xcode 26.6), which gets machines when the arm64 `macos-26` pool doesn't; the app it builds is still an arm64 Apple TV build. The build number is the workflow's run number.
- **iOS and macOS build** (`.github/workflows/apple-build.yml`) compiles the iPhone/iPad and Mac app unsigned on every push and pull request. It runs on GitHub's `xcode-27` image, because the iOS/macOS code uses iOS 27.1 SDK APIs.
- **iOS and macOS TestFlight** (`.github/workflows/apple-testflight.yml`) archives the iPhone/iPad and Mac app with Xcode 27, then exports and uploads it with Xcode 26 (Xcode 27's export fails API-key sign-in). Started by hand; choose both, ios or macos. Each platform archives and uploads on its own (steps in `apple-testflight-platform.yml`), so a failed macOS archive doesn't stop the iOS upload; with both, macOS starts after iOS to stay under the macOS runner limit. If a job fails with "The job was not acquired by Runner of type hosted", GitHub had no free macOS runner (a capacity problem, not a workflow bug): open the run and click **Re-run failed jobs**, which re-runs only the platform that failed. Archive and upload are two jobs because no runner image has both Xcode 27 (needed to archive) and Xcode 26 (needed for the export that works).
- After each TestFlight upload, the workflow waits until the build is installable and then tells older installs to update. See [Update screen](#update-screen).
- **CloudKit schema** (`.github/workflows/cloudkit-schema.yml`) generates the iCloud container's schema, imports it into development and checks production against it (action `verify`, read only) with `xcrun cktool`. It runs on GitHub's `macos-26-intel` image with Xcode 26, which gets machines more reliably than the `xcode-27` image. See [iCloud sync](#icloud-sync).

All three apps share the bundle ID `com.lukesanabria.Unwatched`, so they are one App Store Connect app (universal purchase) and one iCloud container. Nothing needs a registered device: the archives are built unsigned, signed ad hoc with their entitlements (`scripts/ci/sign-archive-adhoc.sh` for iOS/macOS), and re-signed for the App Store by the export step.

## Our identifiers

| What | Identifier |
| --- | --- |
| App bundle ID (Apple TV, iPhone, iPad and Mac) | `com.lukesanabria.Unwatched` |
| Share Extension (iPhone/iPad) | `com.lukesanabria.Unwatched.ShareExtension` |
| Widget, Safari extension | `com.lukesanabria.Unwatched.UnwatchedWidget`, `com.lukesanabria.Unwatched.UnwatchedSafariExtension` (created by the workflow) |
| Embedded framework | `com.lukesanabria.Unwatched.UnwatchedShared` |
| iCloud container | `iCloud.com.lukesanabria.Unwatched` |
| iCloud key-value store | `$(TeamIdentifierPrefix)com.lukesanabria.Unwatched` |
| App Group (iPhone, iPad, Mac) | `group.com.lukesanabria.Unwatched` |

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

**E. GitHub secrets** at github.com/lukesanabria/WuTube > Settings > Secrets and variables > Actions > New repository secret

| Secret | Value |
| --- | --- |
| `ASC_KEY_ID` | Key ID from C3 |
| `ASC_ISSUER_ID` | Issuer ID from C3 (a UUID) |
| `ASC_KEY_P8` | The whole text of the `.p8` file, including the `-----BEGIN PRIVATE KEY-----` and `-----END PRIVATE KEY-----` lines. Its base64 (`base64 -i AuthKey_XXXX.p8`) works too. |
| `APPLE_TEAM_ID` | Team ID from D |
| `YOUTUBE_API_KEY` | Optional; TV playback doesn't use it |
| `CLOUDKIT_MANAGEMENT_TOKEN` | For the CloudKit schema workflow; see [CloudKit management token](#cloudkit-management-token) |

**F. iPhone, iPad and Mac** (once, before the first iOS/macOS upload)

An App Store Connect API key can't create or assign App Groups (Xcode's request comes back `NOT_AUTHORIZED`), so the group is set up by hand. The workflow creates the Widget and Safari extension App IDs itself.

At developer.apple.com > Account > Certificates, IDs & Profiles > Identifiers:
1. Click **+** > **App Groups** > Continue. Description `WuTube`, identifier `group.com.lukesanabria.Unwatched`. Continue, then Register.
2. Open the App ID `com.lukesanabria.Unwatched`. Tick **App Groups** and **Siri**. Next to App Groups click **Configure** (or **Edit**), tick `group.com.lukesanabria.Unwatched`, Continue, then **Save** (confirm if asked).
3. Click **+** > **App IDs** > **App** > Continue. Description `WuTube Share Extension`, Bundle ID **Explicit** `com.lukesanabria.Unwatched.ShareExtension`. Tick **App Groups**. Continue, Register. Open it again, click **Configure** next to App Groups, tick `group.com.lukesanabria.Unwatched`, Continue, Save.

At appstoreconnect.apple.com > Apps > your app:
4. In the sidebar, click **Add Platform** (the **+** next to the platform list) > **iOS**. Do it again for **macOS**. The iOS platform covers iPhone and iPad.

**G. Build**
1. github.com/lukesanabria/WuTube > Actions > **tvOS TestFlight** > **Run workflow** > branch `main` > Run workflow.
2. For iPhone, iPad and Mac: Actions > **iOS and macOS TestFlight** > **Run workflow** > branch `main`, platforms `both` > Run workflow.
3. Wait for it to finish (about 15 minutes for tvOS, 25 for iOS/macOS), then 5 to 30 minutes for Apple to process the build.

**H. Testers** at appstoreconnect.apple.com > your app > TestFlight
1. The second person has to be on your App Store Connect team to be an *internal* tester (no review needed). Invite them at Users and Access > **+**, role **Developer** (or Marketing).
2. TestFlight > Internal Testing > **+** > group name `Family` > add both people. Turn on automatic distribution so every new build reaches them. The [update screen](#update-screen) depends on this: a build is only announced once it's in a group.
3. On each Apple TV, iPhone, iPad and Mac, install **TestFlight** from the App Store, sign in with the invited Apple Account, and install WuTube.

## Update screen

When a newer TestFlight build is out, WuTube covers the whole screen with "A new version of WuTube is ready", the installed and new version, and how to update. Nobody has to be told to update.

- **iPhone, iPad, Mac:** an **Open TestFlight** button opens WuTube's page in TestFlight; tap or click Update there.
- **Apple TV:** the screen says to press the TV button, open the TestFlight app, select WuTube and choose Update.
- Every new build is a **required** update by default: the screen has no Later button, so older builds can't be used until they update. A build started with **update_required** unticked is optional: **Later** hides the screen until the next day (or until an even newer build).
- The app checks on launch and when it comes back to the foreground (at most every 3 hours). Offline or when GitHub can't be reached, it shows nothing (or what it learned last time).
- **Settings > Check for WuTube Update** checks right away and shows the installed build. **Preview Update Screen** shows the screen with sample data (on Apple TV it's a button under the check; on iPhone/iPad/Mac long-press or right-click the row).

### How it's published

The TestFlight workflows do it after a successful upload:
1. **Wait for TestFlight processing** polls the App Store Connect API (same API key) until Apple has processed the build (`VALID`) and it's in the internal TestFlight group (up to 75 minutes). Failed uploads never get here. Schema bootstrap builds are never announced.
2. **Announce update to installed apps** runs only after step 1 succeeded, so `build` and `minimumBuild` never name a build that can't be installed from TestFlight yet. It writes the build to [`version.json`](https://github.com/lukesanabria/WuTube/blob/app-version/version.json) on the `app-version` branch (created on first use; it holds only that file). The apps read it from `raw.githubusercontent.com`, which can lag up to 5 minutes. Commits made by the workflow's token don't start any workflow, and nothing on that branch is built.

When starting **tvOS TestFlight** or **iOS and macOS TestFlight**, three options control it:
- **announce_update** (on by default): untick for a build nobody should be told about.
- **update_required** (on by default): builds older than this one must update (no Later button); `minimumBuild` becomes this build. Untick it to make the update optional; then `minimumBuild` stays at the last required build.
- **update_message**: a short note shown on the screen, e.g. "Fixes playback on Apple TV".

If the wait step times out (Apple was slow, or the build wasn't added to a group), open the run and click **Re-run failed jobs** once the build shows in TestFlight. To announce or change something by hand, edit `version.json` on the `app-version` branch in GitHub's web editor: each platform (`tvos`, `ios`, `macos`) has `build` (CFBundleVersion), `version`, `message`, `minimumBuild` and `appStoreId`.

## iCloud sync

Each person's subscriptions and queue sync through **their own** iCloud account: on the Apple TV the app follows the current Apple TV user (see [One Apple TV, two people](#one-apple-tv-two-people)), and on iPhone, iPad and Mac it uses the Apple Account signed in to that device. Luke and MJ each have their own data, and they don't need to share an Apple Family. A tvOS bug can still show one person's library in the other's Apple TV profile; see the same section.

Sync is on by default on Apple TV (Settings > iCloud Sync turns it off). On iPhone, iPad and Mac the app offers to turn it on (Settings > iCloud Sync).

### Production schema

TestFlight builds use the container's **production** CloudKit environment, which has no schema until one is deployed. Until then sync does nothing (each device keeps working on its own data). `xcrun cktool` can only write to the **development** environment, so getting a schema into production takes these steps, once (and again only when the data model changes):

1. **Token.** Make a CloudKit management token and store it as a secret (below).
2. **Schema file.** `cloudkit/schema.ckdb` in this repository is the schema. It's generated from the app's data models by `scripts/cloudkit/generate-schema.sh`, using Apple's documented Core Data to CloudKit mapping ([Reading CloudKit Records for Core Data](https://developer.apple.com/documentation/coredata/reading-cloudkit-records-for-core-data)). After changing a synced model, run Actions > **CloudKit schema** > Run workflow > action `generate`: it rebuilds the file, checks it against the development environment with `cktool validate-schema`, and opens a pull request if it changed. Merge it.
3. **Check development (optional).** Action `export` reads the development schema back into a pull request, so you can compare it with the file.
4. **Deploy.** Actions > **CloudKit schema** > Run workflow > action `deploy`. It imports `cloudkit/schema.ckdb` into development, then tries production. When production refuses (cktool's documented limit), the run summary says so; then open [CloudKit Console](https://icloud.developer.apple.com/dashboard/), choose `iCloud.com.lukesanabria.Unwatched`, choose **Deploy Schema Changes...**, check the list and click **Deploy**.
5. **Verify.** Actions > **CloudKit schema** > Run workflow > action `verify`. Read only: it exports the production schema and compares it with `cloudkit/schema.ckdb` (`scripts/cloudkit/compare-schema.py`). The run passes only when every record type, field, type, index and grant matches; otherwise the log and run summary list each difference. If only order or whitespace differs, it says so and passes. Turn on iCloud Sync after this passes.

Why not the bootstrap build: Apple's own generator (`initializeCloudKitSchema`) only works in the development environment, and every TestFlight build runs against production whatever it was signed with (build 19's installed entitlements say Production). So the **cloudkit_schema_bootstrap** option of the iOS and macOS TestFlight workflow can't create the schema; don't use it.

### CloudKit management token

1. Open [CloudKit Console](https://icloud.developer.apple.com/dashboard/) and sign in with the developer account.
2. Open the account menu (your name or initials, top right) > **Settings**. Apple's docs call this "the Settings section for your user account".
3. Under **Tokens** (management tokens), click **+** / **Generate Management Token**. Name it `GitHub Actions` and create it. Copy the token right away; it isn't shown again.
4. github.com/lukesanabria/WuTube > Settings > Secrets and variables > Actions > New repository secret. Name **`CLOUDKIT_MANAGEMENT_TOKEN`**, value: the token.

The workflow also uses `APPLE_TEAM_ID`, which already exists.

## One Apple TV, two people

The Apple TV app has the User Management capability with **Run as Current User** (`com.apple.developer.user-management` = `runs-as-current-user`). With it, tvOS gives each Apple TV profile its own files, settings, keychain and iCloud account for WuTube, and is supposed to quit and reopen the app when the profile changes ([Apple's documentation](https://developer.apple.com/documentation/tvservices/personalizing-your-app-for-each-user-on-apple-tv)).

**tvOS doesn't always do that.** From tvOS 26.4, switching profiles can leave an app running as the previous or default person, so MJ's profile shows Luke's library. Other apps have the same problem ([Infuse's report to Apple, FB22490168](https://community.firecore.com/t/user-switching-broken-tvos-26-4-update-fix-available-in-tvos-26-6/59339)). tvOS 26.6 is said to fix it, but some people still saw it afterwards. While it happens the app **is** the other person as far as iCloud is concerned: deleting or watching something changes that person's library on all their devices.

If the wrong library shows up, don't change anything in it. Then:
1. Close WuTube: press the TV button twice, swipe up on WuTube.
2. Switch to the other profile and back, then open WuTube. If it's still wrong, restart the Apple TV (Settings > System > Restart).
3. Update tvOS to 26.6 or later.

What WuTube does about it:
- On an Apple TV with several profiles it quits whenever it leaves the screen, so an old process can't be reused for the next person. Every open is a fresh start on the queue; a video resumes where it was. It can't tell a profile switch from opening Control Center unless tvOS sends the app to the background, so switch profiles from the Home Screen.
- Before opening a library it checks which iCloud account the library last synced with. If that's a different account, or the profile has no iCloud account, it leaves that library untouched and opens a separate one. Settings says so.
- A library that has never synced isn't uploaded until someone confirms in Settings that it's theirs.
- If the iCloud account can't be checked (offline), it opens the library without syncing until the next launch.
- It **can't** notice when tvOS starts it completely as the other person, files and iCloud account included. Apple removed the way for apps to ask which profile is active.

(The "one iCloud account per Apple TV" limit people mention applies to system features such as iCloud Photos, which only the default user gets.)

What each person needs on the Apple TV:
1. Settings > Profiles and Accounts (older tvOS: Users and Accounts): each person has their **own profile with their own Apple Account**, signed in to iCloud. A profile without an Apple Account works, but its library stays on that Apple TV.
2. Switch user from Control Center (hold the TV button) before opening WuTube.
3. Each person installs WuTube from TestFlight with their own invited Apple Account.

## Importing YouTube subscriptions (iPhone, iPad, Mac)

Settings > Import Subscriptions (on the Mac also File > Import Subscriptions) opens the import screen:
- **Import from YouTube**: sign in to YouTube in the app; it reads the channels you're subscribed to.
- **Import Podcasts** (also takes files): pick an OPML file, or Google Takeout's YouTube `subscriptions.csv`. To get the CSV: takeout.google.com > Deselect all > tick **YouTube and YouTube Music** > "All YouTube data included" > keep only **subscriptions** > Next > Create export; unzip, the file is `YouTube and YouTube Music/subscriptions/subscriptions.csv`.

Pick the channels to keep and confirm. With iCloud sync on, they reach the person's Apple TV profile too.

## Offline downloads (iPhone, iPad)

Downloads only happen when you ask; nothing downloads on its own.

- **Download a video:** open its menu and choose **Download**, the first item under the row of queue buttons. The same item cancels a running download or deletes a finished one.
  - **Library lists, inbox, search, channels:** long-press the video.
  - **Queue:** swipe the video left and tap **⋯**. Long-press in the queue starts reordering by default; to get the long-press menu there too, turn on Settings > Queue > **Enable Context Menu**.
  - **Detail page:** the **⋯** menu at the top.
- **Downloading also queues the video:** it's added to the end of the queue. A video already in the queue keeps its place, and whatever is playing keeps playing. Deleting a download leaves the video in the queue.
- **Downloads list:** Library > **Downloads** shows progress, failures (tap ↻ to retry), size per video and the total. Tap a finished download to play it, also offline. Swipe to cancel or delete; **Delete All** in the toolbar.
- **Quality:** the same stream the Apple TV plays (VISIONOS client HLS, H.264 up to 1080p). When a video has no HLS stream, the 360p file is saved instead (marked "360p"). Stream links expire after a few hours, so a download starts right away and keeps going in the background.
- **When it fails:** YouTube sometimes refuses part of the 1080p stream for a few seconds. The download then pauses for 5 to 15 seconds and carries on with what it has, up to 30 times as long as it keeps getting further. If that gets nowhere, or the link has expired, it starts again with a fresh link (twice), and then tries the 360p file, most of which YouTube refuses at the moment (December 2026). If nothing works, the unfinished file is removed, the list says why in red with an error code and the build number below it (send a screenshot of that), and you can tap ↻ to try again. It doesn't retry when you cancel, when storage is full, when the video can't be played, or when YouTube is blocking the network.
- **Playback:** a downloaded video always plays from the device (even online), in the native player. SponsorBlock sponsor and self-promotion segments are saved with the download and skipped offline.
- **Badge:** in the queue and every list, a downloaded video has a white ↓ in a dark badge at the bottom left of its thumbnail. While it downloads the badge is a ring that fills up; a yellow ⚠︎ means it failed.
- Downloads stay on that device: they don't sync through iCloud and aren't backed up. Not available on the Mac.
