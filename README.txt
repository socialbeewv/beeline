BEELINE 0.3
===========
NEW IN 0.3
- Gold Beeline logo: app icon, menu bar icon and widget.
- Start automatically: Beeline asks once to open on its own whenever the Mac
  starts or restarts (change anytime: menu > Open at login).
- Notes on the widget: type what you're doing, press Return. It's saved to the
  QuickBooks Time timesheet (and saved automatically when you switch).
- Task on the widget: pick a task type (Graphics, Video editing, Captions...)
  or another QuickBooks job under the same client. Changing the task after the
  first 2 minutes starts a new timesheet, so QB Time shows time per task.
  Task types are editable in clients.json ("tasks": [...]).
- Search clients: Switch > start typing > Return picks the top match.
- Hide clients: hover a client in the list > eye icon. "Hidden clients" at the
  bottom of the list shows them again.
- One-click updates: when a new version is out, a gold Update button appears
  on the widget (and in the menu). Click it: Beeline rebuilds itself and
  reopens in about 1-2 minutes. No deleting or re-downloading.

INSTALL 0.3 (last manual install; future versions use the Update button)
1. Unzip this folder.
2. Terminal: type  bash  (with a space), drag build.command in, press Return.
3. Accessibility: System Settings > Privacy & Security > Accessibility.
   Beeline is a rebuilt app, so switch it off and on. If it still doesn't
   detect clients, select Beeline, click the minus button, then reopen Beeline
   and turn it on when asked.
4. If macOS asks whether Beeline can use the "qbtime-token" in your keychain,
   click Always Allow.

CONNECT QUICKBOOKS TIME
Menu (gold B) > Connect QuickBooks Time... > paste your API token.
Only use your own token on your own Mac: a token clocks in whoever created it.

FILES (all on this Mac only): ~/Library/Application Support/Beeline/
  activity.csv, prompts.csv, qbtime.csv (every QB action), update.log
No screenshots, no keystrokes. Beeline never deletes a QuickBooks timesheet.
