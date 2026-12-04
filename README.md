# Daylist · Open-source macOS menu bar to-do app

Daylist turns action items from **Gmail, Slack, Jira Cloud, Google Calendar, and GitHub** into a prioritized to-do list. Use the native Mac app or open the menu bar to see your top five tasks. Each suggestion includes an excerpt and a link to the source.

[Download Daylist for macOS](https://github.com/aditya-786/daylist/releases/latest/download/Daylist.dmg) · [Project website](https://aditya-786.github.io/daylist/) · [Release notes](https://github.com/aditya-786/daylist/releases) · [Plain-text project guide](docs/llms.txt)

Daylist is free and released under the MIT License. It keeps tasks, settings, and refresh schedules on your Mac. Codex uses your ChatGPT sign-in to read approved sources. Choose Codex, Claude, Gemini, or a custom AI provider to review that content for action items.

## Install and connect

Daylist supports macOS 14 or later on Apple silicon and Intel. Open the DMG, drag **Daylist.app** to **Applications**, then open it from there. The app includes its Python runtime.

The free download is ad-hoc signed. If macOS blocks the first launch, open **System Settings → Privacy & Security → Open Anyway** after trying to open Daylist. [Apple’s guidance for opening apps](https://support.apple.com/en-us/102445)

Daylist 0.11.2 and later check for updates at launch and once a day while running. Use **Daylist → Check for Updates** or the menu bar’s options menu to check sooner. When an update is available, **Update…** opens Sparkle’s install and relaunch dialog. Public releases are available without a GitHub account. If you have 0.11.1, download and install the latest DMG once to enable future in-app updates.

1. Daylist detects Codex from ChatGPT for Mac or the standalone CLI. **Install Codex to connect your apps** offers installation links. [Codex CLI setup](https://learn.chatgpt.com/docs/cli)
2. Daylist reuses an existing ChatGPT session to access source apps. Choose **Sign in with ChatGPT** under **Connections** when prompted. [Codex authentication](https://learn.chatgpt.com/docs/auth)
3. Choose **Connect** beside an app to install or authorize it in ChatGPT. Daylist checks the connection again when you return. App availability depends on your account and workspace. [ChatGPT and Codex plugins](https://learn.chatgpt.com/docs/plugins)
4. Turn on **Include** for the connected sources you want to scan, then choose **Find my to-dos**. Return to **Connections** any time to update your sources or list assignments.

The Codex connection is shared with Codex: disabling a source in Daylist excludes it from scans and does not disconnect your account from Codex. Daylist never requests or copies Gmail/Slack/Jira access tokens.

## AI provider

Choose a provider during setup or under **Settings → AI provider**. Daylist keeps each provider’s settings and uses the model you last saved. Codex handles source access through your ChatGPT session.

| Provider | How to connect |
| --- | --- |
| ChatGPT / Codex | Sign in with ChatGPT or use your existing local Codex setup. Daylist reads your Codex model settings from `~/.codex/config.toml`. [Codex configuration](https://learn.chatgpt.com/docs/config-file/config-reference) |
| Claude | Enter a Claude API key. For an organization-scoped key, enter its workspace ID as well. [Claude API keys](https://platform.claude.com/docs/en/manage-claude/api-keys) |
| Gemini | Enter a Gemini API key from Google AI Studio. [Gemini API keys](https://aistudio.google.com/docs/api-key) |
| Custom endpoint | Enter an OpenAI-compatible base URL and an API key if the endpoint requires one. |

Open the **Model** dropdown to load and search the models available through your API provider. Choose **Enter model ID** if your endpoint provides model IDs separately. For a custom endpoint, use the model ID or alias your provider lists.

Example base URLs for **Custom endpoint** are `https://openrouter.ai/api/v1` for OpenRouter and `http://localhost:4000` for a local LiteLLM proxy.

After saving an API provider, choose **Test connection** to check the selected model with a short sample prompt. Daylist stores each API key in macOS Keychain and sends requests only to that provider’s endpoint. During scans, the selected provider receives source content for task extraction. Use a model that returns JSON and supports function calling for Jira, Google Calendar, and GitHub.

## Lists and rules

Use the list switch in the sidebar or menu bar panel to choose **Personal**, **Work** or a custom list. Each list has its own open, snoozed, completed and dismissed tasks. Daylist remembers the selected list and light or dark appearance on this Mac.

Click the Daylist menu bar icon to see up to five open to-dos from the selected list. The panel uses the same order as **My day**. Higher priority comes first, followed by earlier due dates and then more recently added tasks. Completing or snoozing a to-do brings the next one into the panel.

Open **Lists & rules → New list** to pick a name, an icon and an optional first matching phrase. **New rule** previews which open tasks would follow a phrase before you save it. A rule can look in all sources or just one, and can show matches in any list or hide them. Text matching ignores case and accents and searches the title, description and saved source excerpt. You can also choose **… → Create rule from this task** on any task and shorten its title to the phrase you want. Changes apply immediately to saved tasks and future refreshes. **Review hidden to-dos** lets you inspect hidden items or move an individual task back.

Moving a task by hand takes precedence. Otherwise Daylist applies the first enabled text rule, then your explicit assignments in **Connections**. Automatic sorting considers the action and the linked account it concerns before falling back to the originating account or workspace. Ambiguous Google messages without an identifiable mailbox appear under **Unsorted** if the connected accounts could lead to different lists or the source has no known accounts. Click a task’s title or chevron in the main window to see the source excerpt and sorting reason. **… → Use automatic sorting** clears a manual move. Production deployment approvals still require verification that you merged the change.

## Daily behavior

- In **Settings → Refresh schedule**, choose a daily time or a custom interval in minutes or hours. New setups default to a full refresh every 90 minutes. A daily time uses the Mac's current time zone. Intervals are measured between full refresh starts, with one full refresh running at a time.
- Expand a source in **Connections** to give it its own full-refresh interval. **App schedule** follows the default in Settings. Scheduled scans check the sources that are due, and a manual refresh checks every included source.
- Catches up on launch, wake, or session activation if the latest scheduled scan was missed.
- Enable **Launch Daylist at login** in Settings if you want Daylist to start when you sign in.
- The menu bar app stays running after closing the main window. Quitting Daylist stops the schedule until the next launch.
- A manual or daily refresh works through the saved Gmail and Slack searches. **Settings → New messages** also checks the selected Gmail and Slack accounts while Daylist is running and the Mac is awake. This setting initially follows your existing automatic-refresh preference and can be changed independently.
- Each source checks about five minutes after finding activity. Empty checks stretch its interval to 10, 20 and then 30 minutes. An empty interval reads account and search metadata and uses no model inference. Checks after sleep cover the intervening time. Open **Connections** to see the next check for each source.
- New arrivals get a turn between batches of an ongoing refresh. Search windows overlap by up to 90 seconds to allow for indexing delays. Daylist remembers individual message matches across that overlap, including new replies to an existing Slack thread.
- Closing the window leaves the scan running in the menu bar. An interrupted refresh resumes at its saved position on wake or relaunch, including when daily scheduling is off. **Cancel** keeps saved tasks and pauses work until the next manual or scheduled refresh.
- Selected connectors search in parallel. My Day and the menu bar update after each reviewed batch. Jira, Calendar and GitHub run once. Gmail and Slack continue independently as their queues require. Each pass shares up to 32 reads among its sources.
- A rate limit, temporary service failure or unreadable item schedules an automatic retry. Delays increase up to 15 minutes for a full scan and 30 minutes for a new-message check. Waiting items stay queued across scans. If an account needs access restored, Connections shows the problem.

## Tasks and scope

The first Gmail and Slack searches cover your configured lookback, seven days by default. Gmail checks received and sent mail across each connected account, excluding spam, trash and drafts. Slack checks direct and group messages, explicit mentions and messages you sent, then reads the matching threads. Daylist looks for open requests and commitments with a supporting excerpt.

Each search has a saved start and end time, its own next-page token and a queue of items waiting for review. Long emails are reviewed in overlapping pieces. Slack reply pages have their own saved position. A fetched item stays queued until its review finishes. Each batch saves the resulting tasks and progress together. If a page token expires, Daylist replays that search window and skips identifiers already reviewed.

Every refresh checks for new Slack DMs and mentions since the previous cutoff, including time the Mac was asleep. It gives those searches time to read the newest matching threads and picks up recently queued messages before working through older pages. A DM that also mentions you shares a review when both searches return the same text. Gmail and Slack sent-message searches also check fresh activity alongside an older backlog on a new day. Expand the scan status under **Connections** to see queued items or the time each source is caught up through. Changing the lookback starts a fresh search.

Tasks remain until you mark them Done or Dismiss. Snooze hides a task until the next morning. These actions affect only Daylist. A missing task in a later scan is never automatically completed. Existing IDs and source locations are included in subsequent scans to keep the same action stable across refreshes; semantic deduplication still depends on the model.

For a standalone Slack message that directly asks you to take, review or fix a named ticket, Daylist also checks the request against the original text when the model omits it. On first use with older saved searches, it revisits the last 24 hours of DMs and mentions to recover recent assignments. Older queues keep their saved positions.

Each suggestion has an evidence excerpt and a source link. Gmail, Slack, cloud-hosted Jira (`*.atlassian.net`), Google Calendar and github.com are supported. Self-hosted Jira/GitHub and multiple explicit account selectors are not implemented.

Production deployment approvals appear in your to-dos only after GitHub confirms you merged the pull request for the workflow run's exact commit. Enable **GitHub** in Connections for verification. Daylist checks new requests and existing open reviews, keeps unverified reviews out of both lists, and remembers confirmed decisions. It uses the GitHub connection and can read private run and PR metadata through the Mac's already signed-in GitHub CLI when both identify the same user. Verification uses read-only requests and requires no model inference.

Gmail MIME bodies are converted to readable text locally. Daylist uses short excerpts from nearby replies as context for each primary message. Coverage is limited to visible, searchable content in the stated scope. Attachment contents and requests the model fails to recognize can still be missed. Jira, Calendar and GitHub use a bounded search on each refresh. When a source has multiple accounts, Daylist checks the accounts exposed by Codex.

## Privacy and access

`~/Library/Application Support/Daylist/state.json` stores tasks, evidence excerpts, settings, Done/Snooze decisions and scan progress. Progress contains identifiers, thread links, time bounds, opaque cursors and offsets with a digest for long text. Full message bodies are processed in memory. The directory is private to your user and the state file uses mode 0600 and atomic updates. Corrupt files are preserved. The Mac's filesystem protections apply.

Source reads use ephemeral Codex sessions. A local read gateway validates each tool against the selected source and the connector's read-only annotation. For Gmail and Slack, Daylist fetches specific pages in code and sends the text to the selected AI provider for review. For the other sources, the model can request permitted reads through the gateway. Shell execution, agent delegation, and direct model access to connectors are disabled. Codex handles connector authentication and its service-side data.

## Development

The window and menu bar share a native design system for priority rows, connector symbols, list selection and appearance. The project’s [design guide](DESIGN.md) documents how Daylist combines the Linear and Airbnb references.

Build on macOS with the Swift 6 toolchain and macOS SDK. Use Python 3 to run the bridge tests.

The build script creates a universal app, a drag-to-Applications DMG, and a ZIP in `dist`. It verifies and includes pinned [Python Build Standalone](https://github.com/astral-sh/python-build-standalone/releases/tag/20261026) runtimes for both architectures and turns the [icon artwork](Sources/Daylist/Resources/DaylistIcon.png) into a macOS icon.

<details>
<summary>Original icon prompt for built-in ImageGen</summary>

Daylist macOS app icon. Center a gently raised ivory checklist sheet on a coral-pink squircle, with one bold coral checkmark and two short charcoal lines. Front view, crisp at Dock size, no lettering, a square canvas with a transparent 10% outer margin.

</details>

```sh
swift test
python3 -m unittest discover -s Tests -p 'test_*.py'
./scripts/build-app.sh
open dist/Daylist.app --args --preview
```

`--preview` uses clearly labeled sample tasks and performs no scans, persistence, or login-item changes. `--no-auto-scan` is useful for inspecting the normal app without initiating the first scan. `--state /absolute/path/state.json` isolates app data for local testing.

### Share a release

Increase both version fields in `Resources/Info.plist` before building a release. Create a draft GitHub Release tagged `v<version>` with `dist/Daylist.dmg` attached. Run `bash scripts/make-appcast.sh <dmg-asset-id>` with the DMG's numeric GitHub release asset ID, attach `dist/appcast.xml`, then publish the release. Sparkle verifies the signed feed and DMG before it installs an update. The signing key is in the release owner’s login Keychain under account `dev.daylist.mac.updates`. [Sparkle publishing guide](https://sparkle-project.org/documentation/publishing/)

The default build uses ad-hoc signing and can be shared without paying for Apple Developer Program membership. For optional Apple notarization, supply a Developer ID Application identity and a notarization keychain profile. The script signs the app and runtimes, then staples the ticket before creating the DMG and ZIP. [Apple distribution and notarization documentation](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

```sh
DAYLIST_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
DAYLIST_NOTARY_PROFILE="Daylist Notarization" \
./scripts/build-app.sh
```

The Python bridge has no third-party dependencies. It communicates with the documented Codex app-server over local stdio and emits bounded JSON progress/result messages. It can be checked without invoking a model:

```sh
python3 Sources/Daylist/Resources/daylist_bridge.py connections --codex "$(command -v codex)"
```

Official references: [Codex authentication](https://learn.chatgpt.com/docs/auth), [app-server protocol](https://learn.chatgpt.com/docs/app-server), and [configuration reference](https://learn.chatgpt.com/docs/config-file/config-reference).

## License

The [MIT License](LICENSE) covers Daylist’s source code and original artwork. Third-party dependencies carry their own license notices. Product names and marks belong to their respective owners.
