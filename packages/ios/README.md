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
