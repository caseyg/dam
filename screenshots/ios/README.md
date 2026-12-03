# iOS app screenshots

The app from `feat/ios-app` (commit eb66ca474), built unchanged and run on the iPhone 17 simulator (Xcode 27.2).
No app code was changed to take these screenshots. The app talked to a local stub server with made-up data:
a fake Keycloak issuer for the device sign-in, plus the api-server's tRPC queries and ACP relay. There was no real install to connect to.

| File | Screen |
| --- | --- |
| 01-sign-in.png | Sign in: empty install address |
| 02-sign-in-address.png | Sign in: address entered, Continue enabled |
| 03-device-code.png | Device sign-in: the code, "Open sign-in page", waiting for approval |
| 04-home.png | Home ("All agents"): Needs you, Pinned, Working and Recent sections, plus the loose-approvals banner |
| 05-approvals.png | Approvals sheet: network access, MCP tool call, spend limit |
| 06-session.png | A session: user prompt, thinking, plan, tool calls, reply, composer |
| 07-session-diff.png | The same session with the file-edit tool call expanded to its diff |
| 08-new-chat.png | New chat: agent picker |
