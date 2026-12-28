# Uncommitted Changes - powerca_mobile

**Branch:** `feature-branch-1` (last commit `97964f6` - Bump app version to 2.0.1, build 12)
**Generated:** 2026-12-24
**Total:** 26 modified files (+947 / -264 lines) and 14 new files
(9 chat source files, about 7,570 lines, and 5 Supabase migrations)

The previous version of this file described the work committed in
`bd36f7d Release 2.0.0`; it is still in git history.

---

## Before committing

1. **Phone verification is switched off.**
   `lib/features/device_security/presentation/pages/security_gate_page.dart`
   has `const bool _skipPhoneVerification = true;` (marked TEMPORARY for testing).
   Set it back to `false` before building a release, or new phones skip the OTP check.
2. **Chat needs its database migrations.** Run `supabase/migrations/006` to `010`
   in order in the Supabase SQL editor. Chat already works on the test phone, so
   006-009 look applied; check that `010_mbchat_extras.sql` has been run too
   (pinned chats, profile photos, chat search, job cards).
3. **Commit `pubspec.yaml` and `pubspec.lock` together.** Three packages were added.
4. **Known security gap (not new, but chat follows it).** The new chat tables use the
   same open policies as the rest of the app (`FOR ALL USING (true)`, granted to `anon`),
   and chat files and photos go to the public `attachments` bucket. Anyone with the
   app's public key can read and change chat messages. Fixing this needs the planned
   Supabase sessions + per-firm RLS work, not a change in this commit.

---

## Summary of the work

1. **Staff chat (new feature):** one-to-one and group chats between staff of the
   same firm, with photos, documents, phone contacts, shared locations, job cards,
   typing and online status, read ticks, unread badges, pinned chats, search inside
   a chat, profile photos and phone notifications for new messages.
2. **Chat look:** chat list uses the Home screen's soft blue background, a smaller
   firm-name title, a search icon that opens a search bar, compact filter pills
   (All / Unread / Groups / Direct) and messenger-style rows. Inside a chat the send
   button matches the app's deep blue, sent bubbles stand out more, the notice chip
   is soft blue, and shared locations show a clean address and an "Open in Maps" label.
   The New chat, New group, Name your group and share screens use the same blue
   glow and white list sheet. New group has a search icon, a row of round avatars
   that starts with a dashed "+", a bold "Colleagues" heading, a round deep-blue tick
   on each row and a scroll bar.
3. **Bottom bar:** the active tab is a pill with its icon and name ("Home",
   "Pinboard"). The bar keeps one width on every tab, so "+" never moves.
   Tapping a tab slides the white pill across to it (the name fades in as
   the pill arrives; icons it passes over turn blue).
   Content scrolling under the bar blurs and fades into the page colour
   (Home, Jobs, Leave, Pinboard; light and dark). The Jobs and Leave status
   lists no longer show the bottom bar: they are sub-pages with a back arrow.
4. **Button colours:**
   - Light mode: buttons and selected chips that were near-black are now the deep
     blue of "Save work log" (`#1E3A8A`). The calendar's "today" date, the bottom
     bar and its round "+" button stay near-black navy.
   - Light mode: the selected choice inside a form (Existing client / New
     contact, duration, meeting mode, From-To / Hrs-Min, Single / Multiple
     days, contact group) is a brighter blue (`#2563EB`) with white text, so it
     stands apart from the deep-blue main button. In dark mode it is a gold
     outline (faint gold fill, thin gold border, gold text) next to the solid
     gold main button.
   - Dark mode: the sky-blue accent and the white buttons are now warm gold
     (`#E5B94E`) with dark text.
5. **Dark mode round buttons:** bell, menu, back and search buttons have a soft
   white outline so they don't disappear into the background.
6. **Add meeting tab:** "Appointment / Outcome" uses the same white pill track as
   the job page's "Task summary / Day summary". Once a meeting is saved, the
   bottom bar shows "New entry" next to "Update" (or "Save outcome" on the Outcome
   tab): it clears the form for the
   next meeting on the same page (keeps the date, client/contact choice, mode
   and duration; asks first if there are unsaved edits).
7. **Side menu:** new Chat item with an unread badge, profile photo in the header,
   and a light panel (was deep navy).
8. **Profile photo:** tap your avatar on My profile to take, choose, view or remove
   a photo. Colleagues see it in chat.
9. **Share a job to chat:** share button on the job detail page.

---

## New files (untracked)

### Chat feature - `lib/features/chat/`

| File | Lines | What it is |
|------|------:|------------|
| `domain/chat_models.dart` | 340 | `ChatRoom`, `ChatMessage`, `ChatJob` and other chat models |
| `data/chat_store.dart` | 771 | Supabase access for chat: rooms, messages, files, presence, photos, unread counts |
| `presentation/chat_list_page.dart` | 816 | Chat list: search, All / Unread / Groups / Direct filters, "New chat" button |
| `presentation/chat_room_page.dart` | 2,997 | Inside a chat: bubbles, attachments, search, message actions, wallpaper |
| `presentation/new_chat_page.dart` | 1,179 | Start a direct chat or create a group. Home-style blue glow and white list sheet (`ChatPickerScaffold`), story-style picked-people row with a dashed "+" (`_AddSlot`), round tick per row, scroll bar on the contact list; buttons deep blue (light) / gold (dark) |
| `presentation/chat_widgets.dart` | 408 | Shared pieces: avatar, unread badge, photo picker and viewer, time labels |
| `presentation/chat_location.dart` | 518 | Share-location sheet, address lookup, drawn map preview, `chatPlaceName()` |
| `presentation/chat_job_share.dart` | 507 | Job cards in chat and the "Share to chat" page |
| `presentation/chat_notifier.dart` | 197 | Shows phone notifications for new messages while signed in |

### Supabase migrations - `supabase/migrations/`

| File | What it adds |
|------|--------------|
| `006_mbchat.sql` | Tables `mbchatrooms`, `mbchatmembers`, `mbchatmessages`; functions to open a direct chat, create a group, list rooms, mark read, count unread |
| `007_mbchat_attachments.sql` | File, photo and contact messages (files in the `attachments` bucket under `chat/<room_id>/`) |
| `008_mbchat_presence.sql` | Table `mbchatpresence` for "online" and "last seen" |
| `009_mbchat_location.sql` | Location messages, and read ticks in the chat list |
| `010_mbchat_extras.sql` | Pinned chats, table `mbstaffphoto` for profile photos, `mbchat_search`, job cards |

---

## Modified files

### Config / app

| File | +/- | Change |
|------|-----|--------|
| `pubspec.yaml` | +4 / -1 | Version 2.0.1+12 -> **2.0.2+13**. Added `flutter_native_contact_picker`, `geolocator`, `geocoding` |
| `lib/core/constants/app_constants.dart` | +1 / -1 | `appVersion` 2.0.2 |
| `lib/core/services/app_update_service.dart` | +2 / -2 | `currentVersionName` 2.0.2, `currentVersionCode` 13 (in-app update check compares this) |
| `lib/features/auth/.../splash_page.dart` | +1 / -1 | Welcome screen shows "Version 2.0.2" |
| `lib/shared/widgets/auth_sheet.dart` | +1 / -1 | Doc comment example updated to 2.0.2 |
| Repo-root copy: `/pubspec.yaml`, `/lib/core/constants/app_constants.dart`, `/lib/core/services/app_update_service.dart`, `/lib/features/auth/.../splash_page.dart` | +5 / -5 | The older app copy at the repo root (last touched at 2.0.0) now also says 2.0.2, build 13 |
| `pubspec.lock` | +130 / -2 | Lock entries for the new packages |
| `android/app/src/main/AndroidManifest.xml` | +3 / -0 | Location permissions (fine and coarse) for sharing a location in chat |
| `lib/main.dart` | +1 / -0 | `navigatorKey` so a tapped notification can open the right chat |
| `lib/app/theme.dart` | +18 / -10 | New `buttonBlue` (light) and `darkGold` (dark) constants; buttons, floating buttons, links and dark `primary` use them |
| `lib/core/services/notification_service.dart` | +83 / -8 | Chat notifications (one per chat, replaced on each new message), tap handlers and launch payload |

### Shared widgets

| File | +/- | Change |
|------|-----|--------|
| `lib/shared/widgets/soft_page.dart` | +193 / -42 | Palette: light `pill` is deep blue, dark `accent`/`pill` are gold, new `navy`, `todayFill`, `buttonOutline`. `SoftScaffold`: `titleSize`, `tintedHeader`, `headerBottom`, `headerBackground`, `homeBackground`. `SoftSegmentedChips`: `icons`, `compact`. New `softBlue()` / `softOnBlue()` and `softFormBlue()` / `softOnFormBlue()` / `softFormBlueSide()` helpers |
| `lib/shared/widgets/modern_bottom_navigation.dart` | +408 / -79 | Active tab shows its name in a pill that slides to the tapped tab (the new page starts the pill on the tab you left; one pill drawn and moved, icons under it take the active look; respects "reduce motion"), fixed bar width, shrinks on narrow phones, "+" is near-black like the bar (light) and gold (dark). Frosted fade behind the bar (`_NavBackdrop`): content scrolling under it blurs and fades into the page colour, light and dark |
| `lib/shared/widgets/app_drawer.dart` | +164 / -85 | Chat menu item with unread badge (refreshes when a chat is read and on return to the menu), profile photo, light panel with the Home glow, stops chat notifications on sign-out |
| `lib/shared/widgets/app_header.dart` | +4 / -2 | Round buttons use `buttonOutline`; dark letter on the gold avatar |

### Features

| File | +/- | Change |
|------|-----|--------|
| `features/device_security/.../security_gate_page.dart` | +2 / -2 | **`_skipPhoneVerification = true` - set back to `false` before release** |
| `features/home/.../dashboard_page.dart` | +8 / -3 | Starts / stops chat notifications; calendar "today" uses `todayFill` (stays navy) |
| `features/home/.../modern_work_calendar.dart` | +2 / -2 | Dark-mode highlight colour is gold |
| `features/jobs/.../job_detail_page.dart` | +32 / -9 | "Share to chat" button next to Back |
| `features/profile/.../profile_page.dart` | +98 / -12 | Tap the avatar to set or remove a profile photo |
| `features/appointments/presentation/meeting_page.dart` | +121 / -17 | Appointment / Outcome tab restyled like the job page's tab switch; form choices use the brighter blue; "New entry" button (both tabs, once a meeting is saved) resets the form for another meeting (`_startNewEntry`, unsaved-changes check) |
| `features/appointments/presentation/create_contact_person_page.dart` | +10 / -3 | Selected contact group chip uses the brighter blue |
| `features/home/.../work_log_entry_form_page.dart` | +5 / -3 | From-To / Hrs-Min toggle uses the brighter blue |
| `features/leave/.../apply_leave_page.dart` | +5 / -3 | Single / Multiple days and other choices use the brighter blue |
| `features/jobs/.../jobs_filtered_page.dart` | +7 / -7 | Status list (e.g. "Jobs · Progress") no longer shows the bottom bar; list ends above the gesture bar |
| `features/leave/.../leave_filtered_page.dart` | +7 / -6 | Status list no longer shows the bottom bar; list ends above the gesture bar |

---

## How to check it

Run on the Android emulator (`flutter run -d emulator-5554`), not Windows:

- [ ] Home: active tab shows "Home"; switching tabs keeps "+" in place
- [ ] Tap Pinboard from Home: the pill slides across (no jump), the name fades in, no stray letters; same in dark mode (gold pill)
- [ ] Jobs and Pinboard: content blurs and fades as it reaches the bottom bar, in light and dark mode
- [ ] Jobs > Progress and Leave > a status: no bottom bar, back arrow returns to the tab
- [ ] Light mode: "Add meeting", "Save appointment" and selected chips are deep blue; today's date and the bar's "+" are navy
- [ ] Light mode: form choices (Add meeting, Log work, Apply leave, New contact) are bright blue with white text (dark mode: gold outline); the main button below stays deep blue (dark mode: main gold)
- [ ] Dark mode (Settings > Dark mode): buttons and the active tab are gold with dark text; bell and menu have an outline
- [ ] Side menu > Chat: list, search, filters, open a chat, send text, photo, location
- [ ] Side menu > Chat: read an unread chat, press back to the menu, the Chat count clears
- [ ] Chat > Groups > New group: blue glow, dashed "+", ticks fill deep blue, picked people show in the top row, scroll bar on the list
- [ ] A shared location shows "Anusham Nagar, ..." without a plus code, and "Open in Maps" opens Google Maps
- [ ] Job detail > share button sends the job to a chat
- [ ] My profile > tap avatar to set a photo; it appears in the side menu and chat
- [ ] Add meeting: Appointment / Outcome tab has the white track
- [ ] Add meeting: open a past meeting from Home: Outcome tab shows "New entry" next to "Save outcome"
- [ ] Add meeting: save one, tap "New entry": blank form titled "Add meeting" (same date and duration), save a second one; both show on Home. Edit a field, then "New entry" asks to discard
- [ ] `flutter analyze lib` reports no errors or warnings (4 old trailing-comma notes in `soft_page.dart` remain)
