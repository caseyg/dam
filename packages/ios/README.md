# iOS app

A native iOS client for an install: every Session across every Agent in one list, grouped by who has the ball, with approvals and conversations a tap away.

## Layout

- `PlatformKit/` is a Swift package with no third-party dependencies.
  - `PlatformKit` is the wire: device sign-in, the tRPC client, the owner's live events, the ACP connection, and the projections (the transcript and the home feed).
  - `PlatformAppCore` is the app's state with no UI: sign-in, the workspace and one open Session.
- `App/` holds the SwiftUI screens and the Keychain token store.
  Its Xcode project is generated from `App/project.yml`.

The package builds and tests on Linux, so everything below the screens is checked without a Mac.
The screens need Xcode.

## Build and test

```sh
# Package tests, on a Mac or in the Swift container
cd PlatformKit && swift test
docker run --rm -v "$PWD":/pkg -w /pkg swift:6.2-noble swift test

# The app, on a Mac
brew install xcodegen
cd App && xcodegen generate && open PlatformApp.xcodeproj
```

## TestFlight

`scripts/testflight.sh` archives the app and uploads it to App Store Connect, from where TestFlight installs it on your phone.
It uses plain `xcodebuild` with an App Store Connect API key, so no Apple ID login and no fastlane.
Signing is automatic: Xcode creates the certificate and provisioning profile on the first upload.

```sh
scripts/testflight.sh --check   # validate the setup; sends nothing
scripts/testflight.sh           # archive and upload this app
```

Each upload's build number is the UTC time (`yyyyMMddHHmm`), so it always goes up.
The version shown in TestFlight is `MARKETING_VERSION` in `App/project.yml`.
The archive is kept in `~/Library/Developer/Xcode/Archives`, where Xcode's Organizer shows it.

### One-time setup

1. **Enroll** in the Apple Developer Program at developer.apple.com and wait for it to be active.
   Your Team ID is under Account → Membership details.
2. **Register the bundle ID** at developer.apple.com → Certificates, Identifiers & Profiles → Identifiers → +.
   Choose App IDs → App, with the explicit bundle ID `com.caseyagollan.dam`.
   No capabilities are needed.
3. **Create the app record** at appstoreconnect.apple.com → Apps → + → New App.
   Platform iOS, name e.g. "DAM Agents" (it must be unique across the App Store and can be changed later; the home screen shows `APP_DISPLAY_NAME` instead), language, the bundle ID from step 2, and any SKU such as `dam-ios`.
4. **Create an API key** at App Store Connect → Users and Access → Integrations → App Store Connect API → Team Keys → +.
   Give it the **App Manager** role.
   Download the `.p8` file; Apple offers it only once.
   ```sh
   mkdir -p ~/.appstoreconnect/private_keys
   mv ~/Downloads/AuthKey_XXXXXXXXXX.p8 ~/.appstoreconnect/private_keys/
   chmod 600 ~/.appstoreconnect/private_keys/AuthKey_*.p8
   ```
5. **Write the credentials file**, outside any repository:
   ```sh
   mkdir -p ~/.config/appstoreconnect
   cp scripts/appstoreconnect.env.example ~/.config/appstoreconnect/env
   ```
   Fill in `TEAM_ID` (step 1), and `ASC_KEY_ID` and `ASC_ISSUER_ID` (the key's row and the Issuer ID above the keys table, step 4).
6. Run `scripts/testflight.sh --check`, then `scripts/testflight.sh`.
7. **Install it on the phone.** Install the TestFlight app from the App Store and sign in with your Apple ID.
   In App Store Connect → the app → TestFlight → Internal Testing, add a group, add yourself as a tester, and add the build once it finishes processing.
   TestFlight then offers it on the phone, and every later build reaches that group by itself if you turn on automatic distribution for it.

### Other apps

The script is not tied to this app.
Point it at another app's folder (the one with its `project.yml` or `.xcodeproj`):

```sh
scripts/testflight.sh --project-dir ~/GitHub/other-app --scheme OtherApp --bundle-id com.caseyagollan.other
```

The same API key and credentials file serve every app on the team; each app needs only its own bundle ID (step 2) and app record (step 3).
`--bundle-id` sets the `APP_BUNDLE_ID` build setting, so set the app target's `PRODUCT_BUNDLE_IDENTIFIER: $(APP_BUNDLE_ID)` as `App/project.yml` does; without `--bundle-id` the project's own bundle ID is used.
The app also needs a 1024×1024 app icon without alpha and `ITSAppUsesNonExemptEncryption` set in its Info.plist.
`scripts/make-icon.swift` draws a placeholder icon: `swift scripts/make-icon.swift path/to/AppIcon.png D 3B5BDB`.
The icon in `App/Resources/Assets.xcassets` is such a placeholder.

The settings can also come from the environment: `TF_PROJECT_DIR`, `TF_SCHEME`, `TF_BUNDLE_ID`, `TF_BUILD_NUMBER`, and `ASC_ENV_FILE` for another credentials file.

## How it talks to an install

| What | How |
| --- | --- |
| Sign-in | OAuth device flow on the CLI's public Keycloak client, from `/api/auth/config`. Tokens live in the Keychain. |
| Lists and actions | tRPC over HTTP at `/api/trpc`, as the CLI calls it. |
| Freshness | The `events.owner` subscription on `/api/trpc-ws`. An event carries no state; the app reads again. |
| A conversation | ACP over the relay's WebSocket at `/api/agents/<id>/acp`, with the `platform/*` notifications. |

The home list reads the attention record and the pending approvals, so drawing it wakes no Agent.
Opening a Session wakes its Agent when it sleeps.

## What it does

- Sign in to an install by its address.
- Home: Sessions grouped as Needs you, Pinned, Working and Recent, filtered by Agent, with unread marks and pins.
- Approvals: answer what waits on you, with only the answers each approval takes.
- A Session: the transcript as it streams, tool calls collapsed to a line, thinking, plans and file edits.
- The composer: send, queue behind a running turn, send a queued prompt now, take one back, and stop.
- Permission prompts answered in the Session.
- New chat on any Agent.

## Not yet

- Push notifications. An install has no sender for them, so the app is live only while open.
- A browser sign-in with a redirect back to the app, which needs a Keycloak client of its own.
- Older history than the newest tail, attachments, rewind and fork, chat forms.
- Files, Git changes, terminals, schedules and Agent settings.
- Model and tool approval pickers: a new chat starts on the Agent's chat default.
