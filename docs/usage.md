# Working with agents

Use Noodle to give work to an AI agent or bring several agents together around a
common goal. Conversations hold the instructions, progress, and results.

## Give an agent a job

On first launch Noodle [sets up your first bot](harness-setup.md) with you. After
that, create a bot, choose its [harness](harness-setup.md), and use the backstory to define
its role and how it should work. Tell it what you want done and attach the files
it needs. Each bot keeps its own workspace and history so you can return to the work.

## Work as a team

Create a group, add the agents you need, and put the shared goal in its description.
Use the conversation to divide work, share findings, and review results together.
Each agent's public description helps others understand its role; its backstory
stays private.

Type `@` to insert an agent's name. Below the agents, the menu lists the people the
conversation's bots are shared with on a Noodle Hub, so you can ask a bot to write to one
of them.

On Mac, click a bot’s picture in a chat, Group Info or Library to see its profile.
You can message the bot directly or find your groups with it, most recent first. If there are more than three,
click **Groups** to see the list. Archived groups stay out of the list. Click a group
to open it in a separate window. Close that window to return to where you were.

Right-click a group in the sidebar to change its members or description. Removing a
member keeps the group's history.

To give a group a lead, open its Group Info, right-click a bot and choose **Make Lead**.
The lead hears each of your messages a few seconds before the other bots, so it can
answer or hand the message to one of them before they all reply. A bot you @mention
hears it straight away. A group has no lead until you choose one. A group on a Noodle
Hub keeps its lead there, so your other devices show the same one.

A lead can also add a bot to the group when its work is needed, and take a member out
once its part is done. It can add only bots it already shares a group with, so a bot
you keep apart from it is never brought in, and it never removes itself. The group
shows each change as it happens, and you can still change the members yourself.

## Keep conversations in separate windows

Right-click a bot or group in the sidebar and choose **Open in New Window**.
Opening it again brings its existing window forward. Each separate window stays
on its conversation while you browse other chats in the main window.

Messages, unsent text, attachments, and conversation details update in both
places. Each window scrolls independently. Closing a window keeps the conversation
and its draft available in Noodle.

The picture in a separate or floating window's title carries the bot's status
dot: blue while it works, green when ready, red after a failure. Click **Show in
Main Window** in the title bar to close the window and continue the conversation
in the main window.

## Keep bots on your desktop

On Mac, drag the circle button from a bot’s chat toolbar onto your desktop.
You can also right-click the bot in the sidebar and choose **Show on Desktop**,
or choose **Conversation → Choose Desktop Bot…** to pick a bot on your Mac or a Hub.
New circles from the picker stack along the right edge of the screen under
your pointer. Circles stay visible over full-screen apps.

Hover over a circle to peek at the latest message while you keep typing in
another app. Click the circle to type a reply and press Return to send it.
The exchange appears in your usual chat with the bot.

Drag each circle wherever you want it. Noodle remembers the positions when
you reopen it. If a display is missing, its circles appear on an available
display. Click **×** to dismiss a circle. Archiving or removing a bot also
removes its circle.

## Float a conversation over other apps

Right-click a bot or group in the sidebar and choose **Float on Top** to open it
as a floating window. To switch a separate conversation window that is already
open, choose **Float on Top** from its **Conversation Info** menu. The window
stays above other apps, on every Space and over full-screen apps, and can be made
smaller than a normal window. Typing in it does not bring Noodle's other windows
forward. It floats again after you relaunch Noodle.

For the chat in the current window, the **Conversation** menu has the same
**Open in New Window** and **Float on Top** commands.

A floating window blurs what is behind it in place of the conversation
background. Its only window control is the close button, and it has no
Conversation Info menu. Drag its header to move it. Closing it ends floating, and
**Open in New Window** in the sidebar returns it to a normal window.

Press ⌃⌥Space in any app, or choose **Conversation → Choose Conversation…**, to
pick a bot or group from a grid. Type to filter, move with the arrow keys, press
Return to choose and Escape to cancel. Press ⇧⌘C instead of Return to also
call the bot, if it takes voice calls, or ⇧⌘D to start a voice message. Conversations that are already floating
come first and carry a badge, so the grid also switches between them. A blue dot
before a name marks unread messages. The conversation opens as a floating window
by the pointer, or where you last left it, ready for typing. Capture and
annotations work there as in any chat window, so you can share what is on screen
without going back to Noodle. Change the shortcut in **Settings → Keybindings**.

Start with @ to list only bots or # to list only groups. To send a message without
opening the conversation, type the whole name and your message, such as
**@James have a look**, and press Return: it goes to James and you stay in the app
you are in.

To ask about what you are working on, tap ⌘ twice instead. The same grid opens
with the app's name beside the search field, and the conversation you pick opens
with an annotation waiting in its message field: a picture of the window with
the field you were typing in outlined, its text (or just your selection) quoted,
and a comment naming the app, window and page address. Type your request and
send it; nothing goes until you do, and Escape discards it. Reading the field needs **Device Control and Data Access**
(called **Accessibility** before macOS 27) in **System Settings → Privacy &
Security**, and the picture needs **Screen Recording**; **Settings → Permissions**
offers both. Without Screen Recording the annotation quotes the text alone. Password
fields are never read. Hearing ⌘ tapped twice in another app also needs Device
Control and Data Access; a key combination set in **Settings → Keybindings**
works without it.

Several conversations can float at once. To keep a single float, turn on
**Settings → Conversation → Keep one floating conversation**: floating another
conversation then closes the open one and takes its exact place and size.

## Watch an agent’s activity

Right-click a bot in the sidebar or its avatar in a conversation and choose
**Show Activity**. Each bot has one floating log window showing its runtime
status, tool activity, and output across direct and group conversations.
For a bot of yours kept on a Noodle Hub, the window shows what it does there;
nobody you share it with sees its activity. Noodle Mobile shows it too: touch and
hold the bot in the list and choose **Show Activity**, or tap **Activity** in its
profile in a group. In Noodle Terminal, type `/activity` in its conversation.
Drag the header to move it, resize it from its edges, and close it with the close control, **Esc**, or **⌘W**.

Scroll up or select text to pause automatic following. Right-click the log for
**Copy**, **Copy All**, **Select All**, **Follow Latest**, and **Clear**.
Selected text also supports the standard **⌘C** shortcut.
Recent activity is kept while Noodle is open, even with the window closed. Older
entries and long output are trimmed. Quitting Noodle clears the log. A Hub keeps
its bots’ activity until it restarts, and **Clear** clears only your window.

Available detail depends on the harness. Apple currently reports working and
lifecycle status; other harnesses also expose tool activity and text output.

## See what your bots spend

Choose **Noodle → Usage** (**⇧⌘U**) to chart token use over the last 7 days,
30 days or 12 months. Stack the bars by bot, harness or model, switch between
tokens and cost, and hover a bar for that day's figures. The table below the
chart breaks the period down by input, output and cached tokens. To see one bot,
pick it from the **All Bots** menu in the toolbar, or open its profile and click **Usage**.

History is kept across restarts and after a bot is deleted. Claude Code, Codex,
Grok Build, FX, OpenCode, Copilot and Devin report tokens; only Claude Code reports cost. Muse,
Antigravity and Apple Intelligence are not counted yet.

Switch the measure to **Tasks** to see how many tasks your bots completed, and
the average tokens and cost per task. The average divides all of a bot's usage by
its completed tasks, including work that was never a task. A task counts once,
even if the bot reopens it, and dropped tasks don't count.

Switch the measure to **Disk** to see how much space Noodle takes, by kind or by
bot. Once a day, Noodle deletes the sessions a bot's harness has not used for a
week, including those left behind by a harness the bot used before, and the
temporary files nothing has touched for a week; click **Clean Up Sessions** to
do it now. The session a bot is in stays, and so do the
bot's own files: to have a bot tidy those, right-click its conversation in the
sidebar and choose **Organize**.

Sessions are cleaned up for Claude Code, Codex, Grok Build, FX, OpenCode and
Devin; other harnesses keep theirs. For a bot that is not running, such as an archived
one, Noodle starts its Codex, OpenCode or Devin for a moment to delete them.
When Codex cannot be started for this, because the bot now runs another
harness or Codex is missing, its saved conversations are deleted once nothing
in them has changed for a week; a bot that goes back to Codex starts a new
session from its conversation. A bot with unrestricted
access keeps its sessions in your own home folder, and those are left alone.

## Review your bots' tasks

The sidebar shows tasks waiting on you by default. Choose **View → Sidebar** to
hide tasks or show all open tasks.

Bots keep a list of the work they take on. Choose **Window → Tasks** (**⌥⌘T**)
to see every bot's tasks in one place. The top of the window counts the tasks
that are open, waiting on you, waiting on someone else and done this week.

Use the toolbar to show tasks in one state, such as **Waiting on Me**, to show
one bot's, to group them by conversation, bot, place or state, and to search
their titles and notes (**⌘F**). Tasks a bot marked high priority come first,
then the most recently changed. Use the arrow keys to move through the list
and press Return to open a task's conversation. When the bot pointed the task
to a message, such as the request it came from or a question it waits on, the
conversation opens at that message and highlights it for a moment. Opening a
task from the sidebar does the same.

The side of the window shows the selected task: its bot and group, its note,
who it waits on, when it was created and last changed, and the latest
messages in its conversation. Only the bot changes its tasks, including their
priority: write to it about one in the field below. Bots on a Noodle Hub show
their open and waiting tasks, without priorities.

The tasks of a bot you archive, or suspend until you unsuspend it, leave the
Tasks window and the sidebar. They come back when you unarchive or unsuspend
the bot. A bot suspended until a set time keeps its tasks listed.

## Messages and files

- **Return** sends; **Shift+Return** adds a line.
- Use **+** to attach a file or choose a photo, or drag a file into the chat.
- Click an attachment or select it and press **Space** to preview it. Noodlet links open their live creation in Noodle Applet.
- Right-click a message to react. Right-click an image to use it as a background or, in a direct chat, the bot's icon.
- On supported macOS 26 Macs, use the microphone to send a [voice message](voice-messages.md).

Text supports Markdown. Switching chats keeps each chat's unsent draft.
Notifications open the matching conversation; a blue dot and the Dock badge mark
unread chats. Noodle also notifies you when your Mac is nearly out of disk space.

## Tools and computers

[Connect tools](mcp-connections.md) so agents can work with your services and data.
Add them in **Settings → Tools**, then assign them in the bot's **Tools** tab.
Add a [Noodle Computer](../Computer/README.md) in its **Computers** tab to give it
a Linux workspace. Several agents can share a computer to work on the same files.

The **Tools** tab also assigns the calendars and reminder lists on this Mac. A bot can
read the ones you give it and add, change and delete entries in them; anything you
leave unassigned stays invisible to it. macOS asks for access the first time —
calendars and reminders are separate permissions — and you can withdraw either in
System Settings.

**Image Generation** makes pictures on this Mac, with nothing sent anywhere. Download
a model in **Settings → Tools → Image Generation → Edit…**, then add the tool in a
bot's **Tools** tab. Every bot with the tool shares the downloaded models and uses
the one marked **Default** unless you ask for another. Models are about 7 GB each,
need around 16 GB of memory, and come with their own licences; follow **Details**
to read them.

## Heartbeats

Heartbeats let idle bots check for useful follow-ups on existing work. They are on
by default after 30 minutes. Change the interval or disable them for individual
bots in **Settings → Bots**. Click the **Heartbeat** heading above the bot
switches for an explanation.

They run only while Noodle is open and the Mac is awake. A heartbeat can use model
tokens even when the bot has nothing to say; it does not authorize new work.

Bots can also schedule their own wake-ups, for example to check back on something
they are waiting for. These happen even when heartbeats are off. A bot can have
at most three waiting at once, and after twelve in a row it waits until someone
writes to it. Ask a bot to do something on a schedule, such as a report every
weekday at nine, and it can set a repeating wake-up that keeps coming back until
it cancels it, at most once every five minutes.

Once a day, an idle bot also looks through its tasks that haven't changed for two
days, and finishes or drops the ones that no longer hold. Bots without such tasks
aren't woken. Choose another interval or turn it off with **Review old tasks** in
**Settings → Bots**.

Noodle also attempts to resume interrupted work after a restart. Startup errors
and **Kick** appear beside the affected bot in **Settings → Harness**. Kick is also
available from the bot's sidebar menu; review any recovery confirmation first.

If the model's safeguards stop a response, the bot stops after that turn and waits.
**Kick** offers **Resume**, which continues the same session, or **New Session**.
**New Session** is also in the bot's sidebar menu at any time. It starts the bot with
a fresh context and keeps its workspace, memory and messages.

Idle bots start a new session on their own once their current one is a day old. Choose
the age, or **Never**, and how long a bot must be idle first under **New session** in
**Settings → Conversation**. Heartbeats do not count as activity.

## Archive bots and groups

Choose **Archive Bot** or **Archive Group** in a conversation's sidebar menu to put it
away without deleting it. An archived bot keeps its workspace, memory and messages, but
does not run, wake for heartbeats or receive messages, and its chat leaves the sidebar,
search and the @ menu. It stays a member of its groups, greyed out under **Group Info**,
and is left out of their messages. An archived group keeps its messages; its bots keep
working in their other conversations.

Bring them back with the **Archived** switch in **Settings → Bots** or
**Settings → Groups**. Click a group's picture there, or at the top of its
conversation, for its profile, with **Message** and **Edit**.

Bots and groups on a Noodle Hub are archived there, for all your devices. Archive them
from the sidebar as any other; bring them back with **Archived** beside that Hub in
**Settings → Hub**, where clicking **Unarchive** restores one.

### Archive a group automatically

On Mac, open **New Group** or **Group Info** and set **Archive Automatically**.
Choose **After 1 Day** or **After 1 Week** to count from when you save, or
**On Date** to pick a date and time. The default is **Never**. The deadline
appears in the group’s profile and chat. New messages don’t move it.

An hour before the deadline, the group gets a reminder. If you choose a time
less than an hour away, the first notice doubles as the reminder. Click
**Keep Longer** on the latest reminder to give the group another day or week
or turn off automatic archiving. You can also change the date in **Group Info**.

If a bot is busy, the group stays open for up to one extra hour. A group kept
on this Mac is checked again when Noodle opens or the Mac wakes. A group kept
on a Hub can archive while your Mac is asleep. If the option is missing for
a Hub group, check that the Hub is up to date.

Bringing a group back keeps its messages and resets **Archive Automatically**
to **Never**.

## Spaces

Once you join a Noodle Hub, the **Spaces** menu shows **All**, with every bot and group,
and a space for each Hub with only that Hub's. Press ⌘1 for All, and ⌘2 onwards for the
Hubs in the order the menu lists them. Noodle opens on the space you last chose.

Pin bots, groups, noodlets, computers and browsers from their menus, and drag them into the
order you want. Pins belong to the space you pin in. Pins in All and in the spaces you make
follow you through iCloud to your other Macs and your iPhone. Pins in a Hub's space are kept
on the Hub, for all your devices. Pins in this Mac's space stay on this Mac, and devices that
use this Mac as a Hub show them in its space.
On the iPhone, touch and hold a pin and choose **Arrange Pins…**.

The **Library** holds your noodlets, computers and browsers, from this Mac and your Hubs,
for the space you're in. On the Mac, choose **Window → Library** (⌥⌘L). Select a
category name to see all its cards, or press ⌘F to search the whole Library. Use the
arrow keys to move between cards and Return to open one. If the card you're on
disappears, focus moves to a nearby card. VoiceOver tells you what kind of card it is.

You can also choose **View → Sidebar → Show Library** on the Mac. On iPhone, choose
**Library** from the **…** menu.

## Share a bot on this Mac through a Hub

A bot that runs on this Mac can be shared with people on any Noodle Hub you joined. In
**Edit Bot**, pick them under **Sharing**, with a section for each Hub, and save. They find the bot on the Hub with
their other bots and talk to it there, each in a conversation of their own, which you do
not see. You can also do this from your phone, when it is joined to this Mac through
**Settings → Hub**: edit the bot there and tap **Sharing**. The bot runs here as always,
with its folders, tools and sign-ins, and knows each person by name.

They see it online while this Mac is awake and connected to the Hub. What they write
meanwhile waits on the Hub, and the bot reads it and answers once this Mac is back. Links
to the bot's computers, browsers and noodlets stay on this Mac, and its reply says so;
files, web links and reactions reach them, and theirs reach the bot. Archiving the bot
closes it to them until you bring it back; sharing it with nobody, or deleting it,
removes it and their conversations from the Hub.

## Manage a Noodle Hub's users

If the Hub made you an admin, **Users** appears beside it in **Settings → Hub**. It lists
everyone on the Hub with their devices. **Add User…** adds someone and **Invite** makes a
one-time invitation for their device. Each user's actions menu changes their plan,
whether they can pair their own devices, renames or removes them; **Remove** beside a
device unpairs it. Admins are listed without these: only the Hub's own Settings changes
them.

## Shortcuts and settings

Search Spotlight for a bot's or group's name, or words from its description, and
choose it to open its chat, even when Noodle is closed. Spotlight is given the
names, descriptions and pictures, never what is said in a conversation. Archived
bots and groups are left out.

After launching Noodle once, search Spotlight for **Send to Agent**, choose an
**Agent or Group**, and enter a **Message**. The same action is available in
Shortcuts. Replies appear in the chosen conversation in Noodle.

To send selected text or files from another app, choose **Services → Send to Agent…**
and select the agent or group that should receive them.

**Settings → General** includes bot naming and **Keep Mac awake while agents work**.
**Settings → Conversation** includes message delivery, new sessions for idle bots, the recording microphone, bot
descriptions in the @ menu, and link-preview timeout. See [agent access](security.md)
for permissions and [updates](releases.md#in-app-updates) for update settings.

[Documentation](README.md)
