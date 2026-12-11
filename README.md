# Google Tasks for Omarchy (`emanuel.gtasks`)

An Omarchy bar widget for [Google Tasks](https://tasks.google.com/). A badge on the
icon shows how many tasks are ongoing, colored by the most urgent priority
among them. The panel has **Backlog**, **Ongoing** and **Completed** tabs,
search, color-coded priorities, and descriptions. You can add, check off, reopen,
edit, park, and delete tasks there. Changes sync to Google right away and show
up in the Google Tasks app on your phone.

Everything goes through `gtasks`, a small Python CLI included here that uses
only the standard library. It also works on its own in a terminal.

## Install

```sh
omarchy plugin add https://github.com/Emanuel4100/omarchy-google-tasks.git
omarchy plugin enable emanuel.gtasks
ln -s ~/.config/omarchy/plugins/emanuel.gtasks/gtasks ~/.local/bin/gtasks
```

Optional quick-add shortcut, in `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + SHIFT + T", "Google Tasks", "omarchy-shell emanuel.gtasks compose")
```

## Setup

The plugin has no server and no shared Google app. You sign in through an
OAuth client that you create yourself, so your tasks only ever go between your
computer and Google. Creating the client is a one-time setup in Google Cloud
(about 5 minutes, free):

1. Create a project at https://console.cloud.google.com/projectcreate
2. Enable the **Google Tasks API**:
   https://console.cloud.google.com/apis/library/tasks.googleapis.com
3. **Google Auth Platform → Branding**. Fill in:
   - App name (anything, e.g. `omarchy-tasks`) and your email
   - Application home page: `https://github.com/Emanuel4100/omarchy-google-tasks`
   - Application privacy policy link:
     `https://github.com/Emanuel4100/omarchy-google-tasks/blob/main/PRIVACY.md`
   - Authorized domain: `github.com`

   Then go to **Audience**, choose *External*, and press **Publish app**. Google
   requires the home page and privacy policy before it allows publishing. Apps
   left in *Testing* get their sign-in ended by Google every 7 days. Publishing
   needs no Google review for personal use (fewer than 100 users). It doesn't
   make the app public, because it only works with your own client ID. If
   Google won't accept the links, add yourself under **Audience → Test users**
   instead, and reconnect from the panel once a week. If you forget, the panel
   shows "Sign-in expires in N days" when Google reports a time limit.
4. **Google Auth Platform → Clients → Create client**, type **Desktop app**.
   Download the JSON from the dialog that appears right away. Google shows
   the secret only once.
5. Sign in:

   ```bash
   gtasks auth --client-secret ~/Downloads/client_secret_XXXX.json
   ```

   Google warns that the app isn't verified, because you created it yourself.
   Choose *Advanced → Go to (app name)*. If a checkbox for your tasks appears,
   tick it, then press *Continue*.

The client JSON is copied to `~/.config/gtasks/client_secret.json`, and the
sign-in token is stored in `~/.local/state/gtasks/token.json` (mode 0600).
Don't sync or commit either file. `gtasks logout` revokes the token. See
[PRIVACY.md](PRIVACY.md) for what the plugin accesses.

## How it maps to Google Tasks

- **Ongoing** is your task list (the one picked with `gtasks use`, else your
  first list). **Backlog** is a Google list titled `Backlog`. It is created the
  first time you add a task to the backlog or park one there. Parking (pause)
  and starting (play) move a task between the two lists, so the split shows
  up on your phone as two lists. **Completed** shows the finished tasks of
  both lists, newest first.
- **Priorities** (Critical, High, Medium, Low) are stored as the first line of
  the task's notes: `!critical`, `!high` or `!low`. Medium is the default and
  writes no tag, so tasks made on your phone are Medium. The panel hides the
  tag and shows the rest of the notes as the description. To set a priority
  from your phone, type the tag as the first line of the notes.
- **Clear completed** deletes the finished tasks of both lists from Google,
  not only the ones loaded in the panel. It asks once before it deletes.
  (Google's own "clear" only hides finished tasks, and the panel shows hidden
  ones, because Google's phone apps hide a task as soon as it is checked off.)

## Using the widget

| Action | Effect |
| --- | --- |
| Click | Open the panel |
| `SUPER + SHIFT + T` / middle-click | Open the panel with the cursor in "Add a task"; again to close |
| Right-click | Refresh |

In the panel:

| Key | Effect |
| --- | --- |
| `n` (or `a` / `i` / `o`) | Add a task to the tab you are on (Ongoing when on Completed) |
| `/` | Search titles, descriptions and priority names |
| `h` / `l` / Left / Right | Backlog, Ongoing, Completed |
| `j` / `k` / Up / Down | Move between tasks |
| Space | Check off or reopen the selected task |
| Enter | Show or hide its description |
| `e` | Edit title, description and priority (Enter saves, Esc cancels) |
| `p` | Park in the backlog, or start a backlog task |
| `1` – `4` | Set the priority: Critical, High, Medium, Low |
| `x` twice | Delete the selected task |
| `Shift+C` twice | Delete all completed tasks (on the Completed tab) |
| `Shift+H` / `Shift+L` | Previous or next list, when you have more than one besides Backlog |
| `r` | Refresh |
| Esc | Leave a field, then close |

In the add field, Tab moves to the description, and Shift+Enter starts a new
line in it. Click a task to show its description. Hover over it for the
expand, park or start, edit, and delete buttons. Click the circle to check it off.

The letter keys also work while a non-Latin keyboard layout (Hebrew, Russian,
…) is active: they are read by their position on a US keyboard.

`omarchy-shell emanuel.gtasks compose` (the shortcut from Install) opens the
panel ready to add a task, or closes it when it is already open. The
`open`, `close`, `toggle` and `refresh` methods also work.

Settings (`omarchy bar set emanuel.gtasks <key> <value>`): `showCount`
(default `true`) and `refreshMinutes` (default `5`).

## CLI

```text
gtasks show [--all]                      tasks in the current list and the backlog
gtasks add Buy milk --priority high      add a task (--notes, --due 2026-10-20,
                                         --backlog to add it to the backlog)
gtasks done|undo|delete TASK_ID          change a task (ids are shown by `show`)
gtasks edit TASK_ID --title "New title"  rename a task; --notes, --priority and
                                         --due change those ("" clears them)
gtasks move TASK_ID --to backlog|main    park a task, or bring it back
gtasks clear                             delete the completed tasks of the
                                         current list and the backlog
gtasks lists / gtasks use Work           list task lists / pick the default
gtasks --json snapshot                   the JSON the widget renders
```

Not supported yet in the panel: setting due dates (use `gtasks edit --due`)
and reordering. Use the browser button in the panel for those.
