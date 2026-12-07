# Per-account notifications and profile badge (macOS) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** With several accounts logged in, the user chooses which accounts show notifications and, separately, which accounts' unread counts are summed into the badge on the profile/account icon.

**Architecture:** Two sets of excluded account peer ids (`PeerId.toInt64()`) live in the shared `InAppNotificationSettings`. `SharedNotificationManager` drops messages and stories of an excluded account (the active one too), `GlobalBadgeNode(collectAllAccounts:)` sums only the other accounts that are not excluded from the badge. The global "All Accounts" switch (`notifyAllAccounts`) is no longer read; the field stays in storage for compatibility. Settings → Notifications replaces that switch with two lists of account switches.

**Tech Stack:** Swift, SwiftSignalKit, Loom (`settings.notifications.loom`, `NotificationsLoomLibrary`).

**Spec:** agreed in chat (option B: two independent lists). No design doc by owner preference.

## Global Constraints

- Default: every account notifies and counts (empty sets).
- Excluded from notifications = no notifications from that account even while it is the active one.
- The profile badge keeps excluding the current account (unchanged behaviour); the badge list only filters the others.
- Calls are not affected.
- Deployment target macOS 10.13; no code comments; strings only via `Localizable.strings` (UTF-16) + `python3 -B tools/l10n gen`.
- Previous `notifyAllAccounts == false` is not migrated (owner's fork; documented call).

## Review Focus

- An account that logs out and back in keeps its peer id, so its exclusion survives (keyed by peer id, not record id).
- Excluding the active account silences it immediately, without restart (settings are read per notification batch).
- Toggling the badge list updates the profile badge live (signal combines settings).
- One account only: the account sections are hidden (`prefs.accounts == false`).
- Decoding settings saved by an older build (no new keys) yields empty sets.

---

### Task 1: Settings model

**Files:**
- Modify: `packages/InAppSettings/Sources/InAppSettings/InAppNotificationSettings.swift`

**Interfaces:**
- Produces:
  - `public let notificationsExcludedAccounts: Set<Int64>`, `public let badgeExcludedAccounts: Set<Int64>` (coded as `[Int64]` under `"nxa"` / `"bxa"`, `decodeIfPresent ?? []`)
  - `public func notifies(accountPeerId: PeerId) -> Bool`
  - `public func countsInBadge(accountPeerId: PeerId) -> Bool`
  - `public func togglingNotifications(accountPeerId: PeerId) -> InAppNotificationSettings`
  - `public func togglingBadge(accountPeerId: PeerId) -> InAppNotificationSettings`
- Remove `withUpdatedNotifyAllAccounts` (no callers after Task 3).

- [ ] Add the fields with defaults `[]` in the internal init, thread them through every `withUpdated*`.
- [ ] Typecheck: `tools/tgcheck --changed`.

### Task 2: Notifications and badge honour the sets

**Files:**
- Modify: `Telegram-Mac/account/SharedNotificationManager.swift:881` and `:1285` — replace `if !primary, !inAppSettings.notifyAllAccounts { return }` with `if !inAppSettings.notifies(accountPeerId: account.peerId) { return }`.
- Modify: `packages/ChatListUI/Sources/ChatListUI/GlobalBadgeNode.swift` — for `collectAllAccounts`, combine `appNotificationSettings` into the account list and keep only `$0.account.id != account.id && settings.countsInBadge(accountPeerId: $0.account.peerId)` for both the counts and the excluded-peer counts; drop the `notifyAllAccounts` zeroing.

- [ ] Implement, then `tools/tgcheck --changed`.

### Task 3: Settings screen

**Files:**
- Modify: `packages/SettingsUI/Sources/SettingsUI/NotificationsLoomLibrary.swift` — `preferences` adds `accountList`: list of records `{id: String(peerId.toInt64()), title: peer display title, notify: Bool, badge: Bool}` from `activeAccountsWithInfo` (order as given); drop `allAccounts`. New action `notifications.toggleAccount(kind, id)` with kind `"notify"` or `"badge"`.
- Modify: `packages/LoomTelegram/Sources/LoomTelegram/TelegramLibraries.swift` — `preferences` summary (accountList replaces allAccounts), `toggle` summary (no allAccounts), declare `toggleAccount`.
- Modify: `packages/SettingsUI/Sources/SettingsUI/Loom/settings.notifications.loom:61-66` — when `prefs.accounts`:
  - Header `NotificationSettings.ShowNotificationsFrom`, Card with one `SwitchRow(title: a.title, on: a.notify, id: "notify." + a.id)` per account (RowSeparator between), Footer `NotificationSettings.Accounts.NotifyFooter`.
  - Header `NotificationSettings.Accounts.BadgeHeader`, same rows with `a.badge`, Footer `NotificationSettings.Accounts.BadgeFooter`.
- Modify: `Telegram-Mac/en.lproj/Localizable.strings` (UTF-16) + regenerate:
  - `"NotificationSettings.Accounts.NotifyFooter" = "Turned off accounts don't show notifications, even while you are using them.";`
  - `"NotificationSettings.Accounts.BadgeHeader" = "COUNT ON PROFILE ICON";`
  - `"NotificationSettings.Accounts.BadgeFooter" = "Unread messages of the selected accounts are added to the badge on the profile icon. The account you are using is never counted there.";`

- [ ] Implement; `python3 -B tools/l10n gen`; `tools/tgcheck --changed`; `tools/tgprecommit`.
- [ ] Commit (tmacos, Dubai time), merge into master, push.
