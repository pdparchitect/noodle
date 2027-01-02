# Changelog

## [Unreleased]

## [0.80.0] - 2027-01-02

### Fixed

- A notification of a call that waits for you shows its input exactly as it will run, and has Approve only when all of it fits. Open a longer one to read and decide.
- Approve All is there only when the list shows each of the calls in full, and a call you open says how many values it has.
- A conversation no longer opens blank when its newest messages have pictures or cards that are still loading.
- The share button on a noodlet’s card is easy to see on any picture.
- Sharing a noodlet with a Hub that can’t be reached says so, instead of asking you to update the Hub.

## [0.79.0] - 2027-01-02

### Added

- A bot’s page has Activity, next to Tools, to see what the bot is doing on its Hub.
- Choose Hide Suspended Bots in Settings to move bots and groups you have suspended into a Suspended section at the end of the list. They come back when they have a new message, and search still finds them.
- Get alerts for new replies from a Noodle Server while Noodle is closed, once its owner turns them on. Turn them off for a Hub on its page in Settings.
- When a noodlet on your Mac asks for permission, you can answer in Approvals, also when this iPhone reaches the bot only through a Hub you share it on. Turn it on for that Hub in Noodle on the Mac.

### Fixed

- After you send a voice message, you can write the next one right away. The message’s waveform fills as it uploads, and × stops the upload.

## [0.78.0] - 2027-01-02

### Added

- Tap a bot’s picture in a chat, Group Info or Library to find your groups with that bot, most recent first.
- Choose when to archive a group in New Group or Group Info. Tap Keep Longer on the reminder in chat to give the group more time.

### Changed

- Pictures, videos and files in chats open right away. The preview shows download progress, Done stops the download and Try Again restarts it if it fails.
- A noodlet someone shared with you asks before it uses the internet for the first time. Change your choice in Settings.
- Play shows the categories without the names of the shoulder buttons. The buttons still switch between them.
- Why a bot is paused shows in orange instead of red, and in gray when someone suspended it.

### Fixed

- Open Chat and Call Agent could fail to open Noodle from Spotlight, Shortcuts or the Agent control.
- Starting a voice message could briefly freeze the screen while the microphone got ready.
- The bottom of a noodlet was cut off and left a black bar above the home indicator.
- Done in a noodlet opened from Library leads back to Library, in the category and search you came from.
- A category in Library now has Done too, so you can close Library without going back first.
- Opening a chat or scrolling the list could pause while Noodle prepared Home Screen widgets, even with no widget installed.

### What to Test

- Search for a bot and a group in Spotlight. Check their pictures and open each chat. Try a saved Call Agent shortcut and both actions of the Agent control in Control Center with Noodle closed and open. Cancel a Send to Agent prompt and check that no message appears in the chat.
- Answer a call from the Lock Screen. Make a call, switch to speaker and back, then record a voice message.
- Start a voice message and cancel while the microphone gets ready. Check that the screen responds and the microphone turns off. Play a message, record another right away, then play it back. Try again after a call and after closing a noodlet with sound.
- Open chats and scroll during a burst of messages, first without widgets and then with Bots and Noodlets on the Home Screen. Change a pin or space and return to the Home Screen. Check the order, pictures and unread counts.
- Open a bot’s profile from a chat, Group Info and Library. Check that up to three groups appear on the profile and that Groups opens a longer list. Choose a group and go back. Check that archived groups and groups from other Hubs stay out of the list.
- On iPhone and iPad, set a group to archive in a day. Rename it and check that the deadline stays the same. Pick a time a few minutes away, tap Keep Longer on the reminder and check that only the latest reminder offers it. Let the group archive, then bring it back and check that its messages remain and the setting reads Never.
- Tap a large picture or video on a slow connection. Check that the preview shows the thumbnail and progress, and the chat stays free of spinners. Tap Done, reopen it, interrupt the connection and try again. Check that saved files still open offline and that you can swipe between files in the same message.
- Open a noodlet with buttons at the bottom. Check that they show in full, upright and sideways, with the buttons shown and hidden.
- Open a noodlet someone shared with you that uses the internet. Choose Don’t Allow and check that the rest still works. Allow it in Settings and open it again.

## [0.77.0] - 2027-01-02

### Added

- Share a noodlet from Library or a chat card with everyone or selected people on a Hub. Update it later without replacing their saves.
- React to individual bubbles, tables and files in a message. The bot can see which part you meant.

### Changed

- Outside games, Done, Minimize and More sit beside the camera or above the page, leaving the first line clear.
- Creating a bot or group opens its chat with the message field ready. On iPad the chat opens beside the list.
- On-screen controls start hidden outside games. Use Show Controls or Hide Controls in the ••• menu. The choice follows each noodlet between this device and the Hub. A media player with controller support still keeps playing when minimized and clears the floating buttons.

### Fixed

- Reactions on older messages now catch up when you reconnect to your Hub.
- Scrolling up a line in a chat no longer pulls you back to the latest message.
- Dragging a form dismisses the keyboard, even when changing Hubs leaves only a few rows in New Bot.

### What to Test

- Open a noodlet with a search field or dialog at the top. Check that you can tap it in both orientations, with larger text and on iPad. Try Hide Buttons and swipe down to show them again. Check a full-screen game too.
- React to two bubbles with the same emoji. Remove one reaction and check that the other stays. Try a table, a picture and a voice message.
- Create a bot or group and type in the new chat without tapping the message field first. In a short New Bot form, drag to dismiss the keyboard.
- Scroll up a line in a long reply and let go. Try larger text, the keyboard open and a reply still arriving. Scroll to the end and check that new messages appear again.
- Open a non-game noodlet with controls. Show them from the menu, then switch between this device and the Hub and check that your choice sticks.
- While your phone is offline, add or remove a reaction on another device. Reconnect and check the older message without sending a new one.
- Share a noodlet from Library with people on this Hub or another one. Check who shared it, try an update and make sure access ends when the owner stops sharing.

## [0.76.0] - 2027-01-01

### Added

- Add the Noodlet widget to open one noodlet with a tap. The small widget shows its icon. Medium and large show its preview. Show Name controls the title.
- Open shared Pion applets live from Library, Play or chat. The applet and its saves stay on the Mac. Use Wide View to switch from the phone layout to the Mac layout.
- When a bot asks to use a tool in chat, choose a connection, sign in to another account or tap Not Now. Only the bot’s owner can answer.
- Library keeps the previous list while Applet restarts and clears it after confirmed removal.
- Open noodlets can pick up changes you make in another window or on another device.
- Shared noodlets can keep your own favourites and progress on the Hub.
- The app can find your Hub after its internet address changes, when the Hub allows it. The address is encrypted for your device and goes through Noodle Push.
- With an updated Hub, open a noodlet once online to prepare its offline saves. Each store keeps up to 1,024 files and 64 MiB offline. Additional files need a connection. Unsent changes expire after 30 days. Chats tells you if any expired.

### Changed

- Done sits on the left of a noodlet, with Minimize and More on the right. Open More for Keyboard and other actions.
- Choose More → Buttons to put the buttons above the page, float them over it or hide them. Settings keeps separate choices for Play (Hidden by default) and Other Noodlets (Over the Page by default).
- The Bots and Noodlets widgets show your picks in the order you choose, even across spaces and categories. Your other settings fill the remaining places without repeating a pick. Widgets still set to Picked show only your picks.
- Bot and Bots widgets hide the purple exclamation mark by default, including on existing widgets. Turn on Show Waiting for You in Edit Widget to see it.
- Swipe down from the top bar to minimize a game, noodlet or live view. The bottom button is gone. Open in New Window on iPad and Picture in Picture for live views are now in the top bar.
- Library and Play show saved items while each Hub catches up, even with hundreds of chats. On an unmetered connection, the app prepares still previews after chat updates, starting with recent items. Downloads resume after five quiet seconds when you send a message or transfer files.
- Home stays above the in-game cards in Play. Tap it or press Up and A to return to Play.
- Downloaded noodlets open from this device even when the Hub is unreachable. Updates download while you play and open the next time. Secrets still need a connection.

### Fixed

- Opening a live view again while it plays in Picture in Picture no longer leaves chats without touch until you close the small window.
- A game or live view kept small stays within reach when the keyboard takes most of the screen.
- With Play’s menu open on a TV, the phone’s controls steer it, also after a game controller runs out of battery.

### What to Test

- Start a game in Play. After three seconds the buttons fade and “Tap for buttons” shows at the top right. Tap it. From then on only a small handle remains. Swipe down from the top edge too: the buttons should return, the game shouldn’t react and Notification Center shouldn’t open.
- Look for a way to get stuck: turn the phone, take a call, leave the app, switch a controller off, reload the game. Buttons or handle should always be there.
- Open noodlets from a chat and from Library. Try More → Buttons with all three choices, upright and sideways. Check that the first line and the page’s own top buttons are reachable, also in a page that doesn’t scroll, and that the clock stays readable.
- Swipe down on the buttons to minimize, and tap Minimize. Restore, then try VoiceOver’s Minimize action. On iPad, try Shift–Command–M and Open in New Window.
- Start Picture in Picture from a live view and open the same view again from a chat. Check that the chat still reacts. With a game on TV, open Play’s menu, switch the controller off and choose with the phone.
- In Play, press View, then Up and A. Check that Home returns to the game list with the same game selected.
- Pick two bots or noodlets in a widget. They should come first, and your other settings fill the rest. Add a Noodlet widget in each size. Check that Show Waiting for You is off, also in existing widgets.
- Open a Pion applet, turn the phone and switch between Wide View and Phone View. Tap a control after each change, then disconnect.
- Ask a bot to connect Gmail. Try an existing account, switch chats during sign-in, cancel a new sign-in and choose Not Now. In a shared conversation, only the owner should see account names.
- Connect to a Hub with many chats and leave a second Hub offline. Reopen the app. Library and Play should show saved items at once and fill in while chats update. Send a message meanwhile, then switch to mobile data.
- Open a downloaded game in Airplane Mode, save, and quit. Reconnect and check that the save reaches the Hub, and that a newer save from another device wins.
- Change a game on the Hub and open it. Keep playing until the update notice appears, then reopen it. Remove access on the Hub and check that it no longer opens offline after Library refreshes.
- Open the same noodlet on two devices. Shared changes should show on both, personal ones only for the same person. Restart Applet and disable noodlets with an unsent save, and check that it still arrives.

## [0.75.0] - 2027-01-01

### Added

- When your bot opens a noodlet, a notification and a mark in Chats point to a permission card in your direct chat. Pair your iPhone or iPad directly with the Mac running the bot. A separate Hub that shares the bot doesn’t forward questions. Answer macOS system prompts on the Mac.
- Noodlets running on your phone can tap back or rumble a game controller. Turn on Haptics for Noodlets and On-Screen Controls in Settings to feel them.
- Minimize a noodlet or live view to a floating picture while you chat. Drag it into a corner or tuck it against an edge. On iPad you can also open a local noodlet in a separate window.
- Games pause by default in the corner. Music can keep playing. Live streams offer Picture in Picture on supported devices.
- Launch noodlets from a single icon, an icon grid or a full-width preview. Choose a category, a space, pins, recent items or your own selection.
- Bot widgets show who’s working. Bots can put requests first, show status and count who’s waiting on the Lock Screen.
- Computers and browsers show the pictures of the bots that use them, with a count for any others.
- Tap Paste beside the keyboard control to send text to a live computer, browser or noodlet. Only the text you choose to paste is sent.
- Open bots, groups and noodlets by name from Spotlight. You can turn off Show in Spotlight in Settings.
- Open a noodlet by name with Siri or Shortcuts.

### Changed

- Noodlets you already have open faster.
- If a first download stops, open the noodlet again to continue where it left off.
- Updating a large noodlet downloads only what changed, and carries on where it stopped if you close it. You can play the previous version meanwhile.
- After sleep, or when you move between Wi-Fi and mobile data, Noodle reconnects to each Hub by itself, and one that’s off no longer holds up the others. A quick look at another app keeps the connection.
- In Play, the Noodle logo sits beside the tabs. Press the controller’s shoulder buttons to switch categories and return to the last card you chose in each.
- On iPhone and iPad, Chats briefly shows up to two notices for Hubs that just went offline. Swipe to dismiss. Brief drops leave the message field and bot dots alone. Hubs shows when a connection was lost if known, and lets you retry.

### Fixed

- On iPhone, Done and Keyboard no longer cover the switch between Desktop, Terminal and Files. The switch shows icons when space is tight.
- Moving back up to the first row or the tabs in Play brings the whole top row into view.
- On iPhone and iPad, the reconnecting indicator now lines up with the end of the banner or the start of the line at accessibility text sizes.

### What to Test

- Open a noodlet that needs permission through a bot. Answer in the direct chat or on the Mac and check that the question and notification disappear on other devices.
- Update a large game after a small edit. Close it during the download and reopen it. Check the remaining bytes on the phone and TV, and try playing the previous version during a large update.
- Open a computer from a card. Tap the display, terminal and folder, then try Keyboard and Mark Up on Desktop. Turn the phone sideways and try again with the largest text size. Check that the switch stays in place and VoiceOver reads each name.
- Check a haptic game with the setting off and on. Try short taps and longer vibrations. Minimize, take a call or leave the app mid-effect and check that it stops without replaying.
- Try a controller with rumble, then use the phone’s controls while the game is on TV. Feedback should follow the device in your hands.
- Open a noodlet from a chat or Library. Minimize it during a download, switch chats, send a message and tap the picture. Check that the same page returns.
- Type a long message, rotate the phone, take a call and try larger text and VoiceOver. Drag the picture from its center and its ×. Neither drag should open or close it. Push it past an edge and pull it back.
- Try a game and a music player, open another noodlet and cancel the switch. Then confirm a switch and check sound and rotation. On iPad, open a second window and check that chat links reach the main one.
- Minimize a live browser, computer or streamed noodlet. Try Picture in Picture across apps, then disconnect the Hub.
- Edit a Bots widget. Try Latest First and Show Status, answer a request, then leave one Hub offline for 15 minutes. Its working rings should disappear. Check that times show one unit without seconds.
- Add Noodlets widgets in all three sizes. Try games, a private pick, changing pins and opening a card with another player running. Check light, dark and tinted appearances. Tap a deleted noodlet before the widget updates and check that the notice appears only once.
- On iPhone, iPad and TV, switch Play categories with L1 and R1 or LB and RB. Check that each remembers your card and the buttons work in a game. On the grid, hold Up to reach the tabs and check the first row is fully visible.
- Check Computers and Browsers in Hub details and when editing a bot. Look for the current bot first, try larger text and VoiceOver, and check the names in the Delete prompt before cancelling.
- Try a game with four buttons upright and sideways. Look for the diamond on the right, shoulder buttons above and rows when a second stick leaves too little room.
- Search from the Home Screen and Lock Screen with Noodle closed. Try two Hubs with the same bot name, a group and a private noodlet. Rename and archive a chat, disconnect or leave a Hub, then turn off Show in Spotlight and check the results disappear.
- Switch away for two seconds and return. A healthy Hub should stay connected. While a long operation runs, check that a quick answer from the same Hub keeps the original route (#912).
- Slow the current Hub route with another address available. Check that chats catch up, sends arrive once and no alternate checks start while the app is in the background (#912).
- With two Hubs joined, take one offline. Switch between Wi-Fi and mobile data, then lock and unlock the phone. Check that the reachable Hub catches up without waiting for the other (#912).

## [0.74.0] - 2027-01-01

### Added

- Activity shows the model the bot is running as soon as its harness reports it.
- Touch and hold a noodlet card to play its video preview. On iPad, you can also point to it.

### Changed

- Hold a game’s Library card to see whether it lacks controller support. When its maker is available, choose Ask for Controller Support to open an editable draft in their chat.
- Play shows only games and other noodlets with controller support. Switch categories using the tabs, which appear only when there’s more than one category. Games without controller support still open from the Library.
- If a noodlet finds no Bluetooth devices after ten seconds, the picker suggests what to check and keeps looking.
- Private requests for files or secrets have a purple lock and outline until you answer or the request ends.
- In Edit Bot, one Sharing row shows the total across Hubs. Choose a Hub to see its people.

### Fixed

- Pulling down to refresh chats draws the Noodle wordmark below any offline Hub banners.
- Offline Hub banners stay the same height while Noodle retries, so the chat list stays in place.
- Choosing a game in Play’s switcher opens the highlighted game even when the Library changes order.
- Activity now shows when a bot is using a temporary login and clears the label when it returns.
- When a game downloads, the TV and phone both show its progress over the saved preview until the game appears.

### What to Test

- Pull down with zero, one and two offline Hubs. Check that the word stays between the banners and the first row as Hubs reconnect.
- Try reconnecting with one and two offline Hubs. Check that long names shorten on one line, wrap at accessibility text sizes and remain complete in VoiceOver.
- Check that Play shows only titles with controller support. Try a Library with one playable category and then two. Tabs should appear only with two or more.
- Hold a game card without controller support in the Library. If its maker is available, choose Ask for Controller Support and check that the message opens as a draft.
- On iPhone, open the second game in Play, bring up the switcher and choose the first game by touch and by controller. Check the title against the game that starts, then return to Play and check the highlighted card and preview.
- Check that a Bluetooth picker with no results offers help after ten seconds and lists devices that appear later.
- Check that only unanswered private requests are purple. Try Share and Decline in light and dark mode with Increase Contrast on.
- Check that Activity starts with the harness name, follows a model switch without reopening the screen and clears the subtitle when the bot stops.
- Open Activity while a bot is using another login. Check that its name is marked temporary and disappears when the bot returns to its own login.
- Hold a noodlet card with a video in a group, then tap to open it. Check that Reduce Motion keeps the picture still.
- Open Sharing with one Hub and then several. Check that the counts follow changes when you go back and that an offline Hub leaves the others available.
- Start a game from Play, the Library and a conversation. Connect or disconnect a TV while it downloads. Check both screens through unpacking, startup and a failed download. With Reduce Motion on, the preview should stay still.

## [0.73.0] - 2026-12-31

### Added

- In Play, pause on a game to see a silent video preview when one is available.
- Play shows a grid of games and noodlets on iPad and connected screens. The iPhone keeps its carousel.
- Press B to leave Play from the carousel. On controllers without View, hold Menu for one second to return from a game to Play.

### What to Test

- Check B on iPhone and in a narrow iPad window. With a controller without View, tap Menu for the game’s own menu, then hold it to return to Play.
- Tap a game on iPad to select it and tap it again to play. Rotate or resize the window and check that the same game stays selected. On a connected screen, use the phone controls or a controller to switch tabs, launch a game, return and exit Play.
- On iPhone, swipe quickly through Play, then rest on a game with a video. Only the centre card should fade into a silent preview. Start the game or switch apps to stop it. Check that Reduce Motion and Low Power Mode keep pictures still. With Low Data Mode on Wi-Fi or mobile data, only cached previews should play.

## [0.72.0] - 2026-12-31

### Changed

- Share a file or secret privately for one use, one hour or one day. You can still remove it early.

### What to Test

- Check that Share Privately offers only those three choices. Share a file for an hour, check the time on its card and remove it early.
- Move a large file to and from a computer on an updated Hub. Files shows when the Hub is copying, and you can cancel that step.

## [0.71.0] - 2026-12-31

### Added

- The Library has a Private category for noodlets marked private.
- Poke a bot to hear how it is getting on: touch and hold it, or a group, and choose Poke. It answers in a few lines, without you typing anything.
- Show the Library among your chats: turn on Show Library in Settings → Conversation List, and each category of noodlets, your computers and your browsers come under your bots and groups, as icons or rows.
- A computer’s card in the Library shows what was last on its screen, also while the computer is off. The Hub needs its next version too.

### Changed

- Hold a card in the Library and it shows nearly as wide as the screen, in the shape of its picture.

### Fixed

- Something you share privately is shared once, also when the connection drops and you try again.
- A file shared for one use that the bot still has open says so on its card, and you can remove it.
- Tap an annotation in a conversation to read it: your comment, then the text or picture it is about. It opened as a plain file, with IDs, or showed only its name.

## [0.70.0] - 2026-12-30

### Added

- Library, in the … menu: your noodlets by category, with the ones you opened last under Recent, then your computers and browsers, from every Hub you joined. Tap a card to open it, or touch and hold a noodlet to play its preview video. It follows the space you're in.
- Pin noodlets, computers and browsers beside your bots and groups: touch and hold one in the Library, or in what a search finds, and choose Pin.
- Put your pins in the order you want: touch and hold one, choose Arrange Pins… and drag them. The order is the same on your Mac and your other devices.
- Search finds your noodlets, computers and browsers by name too.
- Share files and secrets, such as an API key, with your own bot privately: tap + and choose Share Privately. A bot can ask for them too, and its message has Share… and Decline. What you share is kept out of the conversation, and goes after one use, an hour, a day or when you remove it.

### Changed

- Play shows every noodlet your Hubs keep for you, the ones you opened last first. It used to look for them in your conversations, so older ones went missing.
- What you pin in All follows you through iCloud to your Mac and your other devices, as your own spaces do, and stays in the order you put it in on the Mac. The first time, the pins each device had are put together, so none is lost.

### Fixed

- Your computers and browsers show even when the Hub can’t list your tool connections. Before, one failing kept the others from loading.

### What to Test

- Pin a bot in All on the iPhone, and it shows pinned in All in Noodle on your Mac. Change the order of your pins there, and the iPhone follows.
- Pin a noodlet and a computer from the Library, then choose Arrange Pins… from a pin's menu and drag them among your bots. Your Mac shows the same order.
- Open Play: noodlets from long ago are there. Open a noodlet, a computer and a browser from the Library too.
- Share a secret with a bot privately, ask it to use it, then tap Remove on its card. Ask the bot to request a file, and answer from the card.

## [0.69.3] - 2026-12-30

### Changed

- When your Hub or your plan there leaves out browsers, Noodle no longer lists them or offers them to your bots.

### What to Test

- On a Hub whose owner turned browsers off for your plan, open your profile and a bot's settings: Browsers isn't listed. Turned back on, your browsers are there as before.

## [0.69.2] - 2026-12-29

### Changed

- When your Hub or your plan there leaves out computers, Noodle no longer lists them or offers to make one. When it leaves out noodlets, Noodle no longer offers to open them.
- A noodlet that runs on your iPhone or iPad keeps what it downloads from the web and uses it again, so covers and pages it showed before come up faster.

## [0.69.1] - 2026-12-29

### Changed

- A computer without a screen opens to a terminal, also from a bot’s card, and Terminal comes before Files. Live, a picture of the bot’s terminal, is gone.
- Run on Hub is offered for a noodlet only when your Hub lets you run noodlets on it.

### Fixed

- A noodlet’s symbol sits in the middle of its icon. It was slightly off, most often to the left.

## [0.69.0] - 2026-12-28

### Added

- Open noodlets made by bots on a Noodle Server on Linux.
- Noodlets can connect to Bluetooth Low Energy devices near your phone, such as heart rate monitors, sensors and lights. You allow it once per noodlet and choose the device from a list each time.

### What to Test

- Ask a bot for a noodlet that shows a Bluetooth device’s battery or heart rate, and open it. Noodle asks once, then iOS asks. Tap its connect button, choose the device: its values show. Switch the device off: the noodlet says it went. Tap connect and Cancel: nothing connects.

## [0.68.1] - 2026-12-28

### Fixed

- A link to a device on your own network, such as http://nas.lan/ or an address written as http://127.1/, no longer gets a preview, which opened the page without asking.
- A chat’s shared computers and browsers no longer list one that was deleted from your Hub, which opened an empty window.

## [0.68.0] - 2026-12-27

### Added

- A bot’s profile shows how long ago it set its status, dimmed once it is old, as on the Mac. The Hub needs this update too.
- A computer you keep on a Hub has a screen of its own, with Desktop, Files and Terminal switched at the top. Open it from its card in a conversation, or in the Hub’s details under Computers: tap **⋯** beside it, then Open. Its shell, folder and transfers go on while you look at another part, and end when you tap Done. Bots wait only while Desktop shows. The Hub and Noodle Computer need this update too.
- Files opens a computer’s folders. Make a folder, rename, duplicate or delete, share a file or save it to your phone, and upload files, photos and videos from it. Only an empty folder can be deleted.
- Terminal opens a shell of your own in the computer, starting it if it is stopped, with Esc, Ctrl, Tab and the arrows above the keyboard. What runs in it can’t read or change your phone’s clipboard; Copy and Paste are yours.
- Right-click in a live view of a computer by tapping with two fingers, or with the right button of a mouse on iPad.

### Fixed

- Music from another app, such as Spotify, goes on when you open Noodle. Only a call, a recording or a voice message stops it, and it goes on once that ends.
- A comment on a message quotes it as it reads, as on the Mac, with bold and links shown as in the message, instead of with its Markdown, such as `**`. The comment in the conversation and what the bot gets are clean too.
- A comment in a conversation shows the message it quotes in normal type instead of as code, and both the quote and your own words with their bold and links. Comments already sent show this way too.

### What to Test

- Play music in Spotify or Music and open Noodle, then a conversation with a video background: the music goes on. Call a bot: it stops, and goes on after the call. The same with a voice message, played or recorded. Open the conversation again: the music still goes on.
- In a Hub’s details, tap Computers, then **⋯** beside a computer and Open. It starts on Desktop, or on Files for a computer without one. Switch to Files, open a folder and go back up with Enclosing Folder. Make a folder, rename it and delete it. Tap a file: it downloads and the share sheet opens, where Save to Files keeps it. Upload a photo or document with **+**, and cancel a large one halfway.
- Run a command in Terminal, switch to Desktop and back: what it printed is still there. Start a large upload, switch to Terminal and back: it goes on. Open a computer from its card in a conversation: the same switch shows, and Mark Up works on Desktop. Turn the phone sideways on Desktop: the switch is at the top. A card for a browser or a noodlet looks as before.
- In a computer’s Files, tap **+**, then Upload Photos…. Choose a few photos and a video: each uploads in turn with its progress, and arrives as the original, not a smaller copy.
- Open Terminal on a stopped computer: it starts, then shows a prompt. Type a command, use Ctrl and C to stop one, and the arrows for earlier ones. Turn the phone sideways: the text fits the new width. Type `exit`, then tap Open Again.
- In a live view of a Windows or Mac computer or a desktop, tap with two fingers on an icon: its menu opens. Tapping, double-tapping, scrolling, dragging and zooming work as before.
- Hold a message that has bold text or a link and tap Comment…: the quote above the field looks like the message, with no `**`. Save it and send: the comment in the conversation shows the same words in normal type, here and on the Mac. A comment you sent before this update shows no `**` either. Comment on some code in a patch: its lines still show as code.
- In a group, tap the picture of a bot that has a status, on a Hub with this update: its profile shows under the status how long ago it was set, such as “2 hr. ago”. A status older than the Hub’s heartbeat, 30 minutes unless you changed it, is dimmed. On an older Hub the status shows with no time.

## [0.67.0] - 2026-12-26

### Added

- In a patch’s review, comments made on it show under the lines they quote, whether sent or still waiting above the message field, and each file in the list shows how many it has, as on the Mac. An older comment shows once its message has loaded.
- Comment… at the top of a patch’s review comments on the whole patch, and Mark Up in a file marks a part of what shows to comment on.
- Approve a tool’s calls for a while from your phone, as on the Mac: in a held call, the **⋯** button beside Decline offers Approve for 15 Minutes, 1 Hour, 4 Hours or the Rest of Today. The bot’s waiting calls to that tool are approved, and new ones run without asking until then. The Approvals section shows each tool approved this way and until when, with **Stop**, also when no call waits. For bots that run in Noodle on your Mac or in Pion, once either is updated; bots a Hub runs still ask each time.
- Decide several held calls at once: the **⋯** button beside the Approvals title, and the one in a held call, approve or decline every call listed, or one bot’s calls to one tool, and say how many. Only calls the list shows are decided, oldest first.
- Mark Up in a live view of a computer or browser, as in a file: it freezes the picture, you drag a box on it and write a comment, which waits above the message field. The bot gets the whole screen with your box on it. Zoom in first to mark something small. Comment… in its menu comments without a box.

### Changed

- In a patch’s review, tap anywhere on a line to pick it for a comment, not only on its numbers; tap it again to let it go. To pick several, hold a line and drag up or down, or drag down the numbers as before. The list scrolls when you drag near its top or bottom, and a line at the bottom says how while nothing is picked.
- A link opens straight in the app for its site when you have it, such as GitHub’s, instead of in the web preview. Other links still open in the preview, if Preview Web Links is on in Settings.

### Fixed

- Tap twice to double-click in a live view of a computer or browser, such as an icon on a Windows desktop. Each tap clicked where the finger landed, a little beside the last one, so two never counted as a double click.
- Approvals follow the space shown, as tasks do: a space lists only the calls held in its own conversations, where it listed every bot’s. A line under them, such as “2 more in other spaces”, counts the rest and shows All when tapped, so none is missed. All still lists every one.

### What to Test

- Open a bot’s computer, tap Mark Up, drag a box and save a comment. Check that the comment waits above the message field with its picture, and that the box sits where you drew it. Zoom in and do it again: you mark the part you see, and the picture sent shows the whole screen. Try it in a browser, sideways, and on a desktop where nothing moves.
- Open a Windows computer’s desktop and tap an icon twice, without zooming in: it opens. Tap one icon, wait a second and tap another: each is only selected. Tap twice on a word in a text editor there: the word is selected. Try the same on a Mac computer and in a browser.
- Ask a bot for a .patch file with a long change and open a file in its review. Tap a line’s code to pick it and tap it again to let it go. Swipe over the code: it scrolls and picks nothing. Hold a line until you feel a tap, then drag down to the bottom edge: the list scrolls and keeps picking until the end of that change, and Comment… and Copy show when you lift. Do the same upwards, and by dragging down the line numbers straight away.
- Swipe back from the left edge over the line numbers, and pull the review down from the top of a file: both still work. Neither happens while you are dragging to pick lines.
- With the GitHub app installed and Preview Web Links on, tap a GitHub link in a message, and its card: the GitHub app opens each time, with no web page first. Tap a link to a site without an app: the preview opens as before. With the GitHub app removed, its links open in the preview too.
- Save a comment on some lines. Check that it shows under them and that the file shows 1 in the list, before and after you send the message. Comment on the same patch from the Mac and check that it shows here too.
- In the review’s file list, tap Comment… and comment on the whole patch. In a file, tap Mark Up, drag a box over a few lines and comment on it: the picture shows the lines as you saw them, in light and dark appearance.
- With VoiceOver, double-tap a line to pick it, and use its Comment action. On a Hub that hasn’t been updated to keep comments, lines can’t be picked and nothing says they can.
- Have a bot hold a call for your approval, then choose a space that bot isn’t in. Check that Approvals doesn’t show the call but says “1 more in another space”, also when the space is empty, and that tapping it shows All with the call. In a space with the bot, the call shows as before.
- With Noodle on your Mac or Pion updated, have one of its bots hold two calls to the same tool. Open one, tap **⋯** and choose Approve for 15 Minutes: both calls leave the list and Approvals shows the tool, until when and Stop. Have the bot call the tool again: it runs without asking. Tap Stop and have it call once more: the call waits for you.
- Have bots hold three or more calls, two of them one bot’s to the same tool. In **⋯** beside Approvals, check that each choice says how many calls it covers, then choose Approve All: they leave the list. Decide one on the Mac while the menu is open: the rest still go through and no error shows.
- In a space that hides some held calls, check that Approve All counts only those listed. For a bot a Noodle Hub runs, check that **⋯** offers no Approve for choices.

## [0.66.0] - 2026-12-23

### Changed

- When a bot asks you to approve a tool call, the tool’s description shows its first three lines, with Show More for the rest, so what the call will do comes right after it. Approve and Decline stay at the bottom of the sheet, and a call with a lot to read opens at full height.
- A bot’s Harness list shows every harness’s profile below it, **Default** for a harness’s own login, once the Hub lends any under a named profile, such as Bedrock. Before, only the named profiles showed one.

### Fixed

- In a group on your Hub, bots your Mac runs show their own pictures again, instead of a generic symbol.

### What to Test

- Ask a bot to use a tool that needs your approval and has a long description, such as Linear’s save_comment. Check that the sheet shows three lines of the description with Show More, then the call’s values, and that Approve and Decline are in view without scrolling. Tap Show More and Show Less, drag the sheet between half and full height, and approve the call.
- A call with only a short value, such as an IP address, opens at half height with its buttons in view.
- On a Hub that lends a harness under a named profile, open a bot’s settings and tap Harness: every row shows its profile, Default for the harness’s own login. On a Hub that lends no profiles, each row shows only the harness.
- Give a bot your Mac runs a picture and add it to a group on your Hub. On the iPhone, check that the group’s picture, the bot’s messages in the group and Group Info show the bot’s own picture, not a generic symbol, and that the Hub’s bots in the group still show theirs.

## [0.65.1] - 2026-12-16

### Fixed

- When a Hub refuses a connection, the app now waits longer between tries instead of retrying every second.
- A voice message you record on this device still plays after it reaches the Hub. Before, playing it showed “The operation couldn’t be completed” with an error code until you opened the conversation again.
- The send button’s arrow is white on the accent, as on the Mac, in the message field and when sending a voice message. Before, it showed the glass behind it and looked grey.

### What to Test

- Open a Hub conversation and check that new messages arrive as they are sent. Quit the Hub, wait a minute and open it again: within about 30 seconds the app reconnects and shows what was said meanwhile.
- In a Hub conversation, record and send a voice message, wait until it is delivered and, without leaving the conversation, play it from its bubble and from its Transcript: it plays with no error. Check that the send arrow is white in light and dark appearance.

## [0.65.0] - 2026-12-14

### Added

- Tasks show an arrow for high or low priority, and the conversation list puts higher-priority tasks first within each group. A task’s details show when it was created, when the Hub provides it.
- Open Conversation in a task’s details shows the message the task is about, highlighted for a moment, when the Hub provides it.
- Show Activity for your own bots on a Noodle Hub that offers it. Touch and hold a bot in the list, or tap Activity in its profile in a group, to see what it is doing as it happens. Touch and hold a line to copy it; Copy All and Clear are in the menu, and Clear clears only the screen.

### What to Test

- With an updated Hub, ask a bot to keep one high, one normal and one low priority task, and show all open tasks in the conversation list. Check that the conversation list shows them in that order with arrows on the high and low ones, and that each task’s details show when it was created.
- With a Hub that hasn’t been updated, check that tasks still appear, most recently changed first, with no creation time.
- With an updated Hub, ask a bot to take on a task from a message well back in a long conversation, then mark it waiting on your answer to a question. Tap the task in the conversation list and choose Open Conversation. Check that the conversation opens at the bot’s question, highlighted for a moment, and that new replies don’t pull it to the end until you scroll there.
- With a Hub on this build, touch and hold one of your bots and choose Show Activity. Send it a message that makes it reply at length: the reply's line grows in place and the screen stays at the end. Scroll up and it stays where you are.
- Copy one line, then Copy All, and paste both somewhere. Clear the screen: new lines keep coming.
- Leave the app with the screen open, have the bot do something, and come back: what it did meanwhile shows.
- A bot someone shared with you doesn't offer Show Activity, and neither does a bot on an older Hub.

## [0.64.3] - 2026-12-12

### Changed

- Tasks and approvals show a bot's Markdown as plain text.

### What to Test

- Ask a bot to make a task with **bold** text and a list in its note, and to ask approval for a tool call with Markdown in its reason. Open both and check they read as plain text, without asterisks or other Markdown marks.

## [0.64.2] - 2026-12-05

### Changed

- The conversation list shows tasks waiting on you by default.

### Fixed

- Mobile keeps updates and read positions from different chat windows when conversations reopen offline.
- Deleting a queued message in another window while its attachment uploads now stops the message from being sent. A message already received by the Hub stays visible.
- Mobile cache cleanup keeps unsent files available and included in backups.
- Queued mobile messages stay available after a restart or changes in another chat window. If the saved outbox is unreadable, a new send leaves it intact.
- Opening Hub files with the same attachment ID in different conversations now returns each conversation’s own file.
- Shared cards keep their own titles and pictures in each chat after relaunch. A failed outbox write keeps the draft available, and deleting one queued message preserves files another still needs.
- Opening Hub attachment thumbnails in two conversations at once now shows the correct picture in each.
- Hub attachment uploads stop with an error if the source file shrinks. Downloads report an error if the bytes received do not match the promised file size.

### What to Test

- Read new replies in two different chats in separate windows, then reopen offline. Check that both replies are visible and both chats stay read.
- Open the same chat in two windows. While one uploads a queued attachment, delete the message in the other. Reopen the chat and check that the message stays gone.
- On a fresh install, open a Hub with a task waiting on you and an open task. Only the task waiting on you should appear in the conversation list.
- Queue a message with a file while offline. Reopen the app and check that the message and file are available to edit or retry.
- Open files and shared cards in two chats, then reopen both after relaunch. Queue two messages with the same file and delete one before editing the other.
- Open pictures in two Hub conversations, then reopen both chats after relaunch and check their thumbnails.
- Send an empty attachment and a file larger than 512 KB to a Hub conversation. Open both on another device and check their contents.

## [0.64.1] - 2026-12-04

### Fixed

- When a paired Hub requires a post-quantum authentication key, Mobile checks that requirement before sending another request over an existing connection.

### What to Test

- Update Mobile on an iPhone or iPad already paired with a Hub. Open a chat and send a message. After updating the Hub, send another message using the same pairing.

## [0.64.0] - 2026-12-02

### Changed

- In New Group and Group Info, bots show where they run only when they run in more than one place, such as the Hub and your Mac: then the Hub's bots show its name too.

### Fixed

- Tasks of a bot suspended until you unsuspend it no longer show in the chat list, as for an archived bot. They come back when you unsuspend the bot. A bot suspended until a set time keeps its tasks listed.

### What to Test

- In Settings, set **Tasks** to **All Open**, then suspend a bot that has open tasks with **Until Unsuspended**. Its tasks leave the list and come back when you unsuspend it. Suspended **For 1 Hour**, its tasks stay.

## [0.63.0] - 2026-12-01

### Changed

- A group with one bot shows a group picture with that bot inside, instead of the bot's own picture.

### What to Test

- Look at a group with one bot in the chat list. Its picture is a gray circle with the bot smaller in its upper left, as the first of two bots sits in a group with two.

## [0.62.0] - 2026-11-30

### Added

- A group on a Noodle Hub can have the bots your Mac runs and keeps on that Hub: choose them in New Group or Group Info. The group shows one as offline while its Mac is not connected.
- Press and hold Send to choose **Send Immediately**. In a group, this applies to the bots you mention.

### Changed

- Noodle's lines in the device's log come under `com.pdparchitect.noodle.mobile` in lower-case categories such as `calls` and `notifications`, and error details show as `<private>`.

### Fixed

- New Computer and New Browser for a bot on a Noodle Hub that keeps no computers or browsers, such as Noodle Server, say so and can't be filled in.
- In a group, messages from a bot no longer on the Hub, deleted or moved to another, show a gray picture and the name "Deleted bot" instead of no picture or name.
- A link card whose page has only a square picture, such as GitHub's logo, shows it whole in the middle of the card instead of blown up and cut off.

### What to Test

- Delete a bot that wrote in a group, then open the group. Its messages show a gray picture with a person, and "Deleted bot" over them.
- Send a link whose page has a square picture or logo. The card shows it whole in the middle; a page with a wide picture still fills the card.

## [0.61.2] - 2026-11-27

### Changed

- Noodle's source is now under the Functional Source License instead of Apache 2.0: free to use, read and change for anything except a competing product, and each version becomes Apache 2.0 two years after its release. Earlier versions stay under Apache 2.0.

### Fixed

- An invitation link or code that picked up spaces or line breaks on its way, such as one copied from a terminal where a long link wraps, is accepted instead of being called not an invitation.

## [0.61.1] - 2026-11-26

### Added

- License in the Help menu, between Help and the bug and feature links.

### Changed

- "Waiting on you" on a task's sheet is no longer in the accent colour, so it no longer looks like a link.

## [0.61.0] - 2026-11-25

### Changed

- Markdown files open laid out with headings, lists, tables and code, and Metal shaders open playing; Preview and Source under the title switch to the text as written, where you can select text and comment on it. Mark Up works on both.
- Noodle no longer adds a Quick Look preview or thumbnail for `.metal` files to the Files app.

### What to Test

- Open a `.md` file a bot sent. It shows laid out; tap Source for the text, select some and choose Comment…, then Preview again.
- Open a `.metal` shader a bot sent. It plays; Source shows its code. Mark Up on the playing shader marks a still of it.

## [0.60.0] - 2026-11-23

### Changed

- Use as Background on a picture or Metal shader now asks first: Use Here sets it in this conversation, and Choose Conversations… lets you tick several bots and groups, on any Hub you joined, and sets it in each.

### What to Test

- Touch and hold a picture in a conversation and choose Use as Background. Cancel leaves the background as it was; Use Here sets it in this conversation, on the Mac too.
- Choose Use as Background again, then Choose Conversations…. Tick two other bots or groups and tap Use: both show the picture, on the Mac too, and the conversation you started in keeps its own.
- Do the same with a `.metal` shader a bot sent. One that doesn't compile says why.

## [0.59.0] - 2026-11-22

### Added

- Approvals: a call one of your bots holds for you, such as suspending a user, shows in a new Approvals section at the top of the conversation list, with exactly what will run and the bot's reason. Tap it to approve or decline. The section shows every Hub's, whatever space is shown.
- Each held call also comes as a notification, even with the app closed or open, with Approve and Decline that decide it without opening the app; tapping it opens the call in full. It is taken back once decided on any device, and the app icon counts held calls with unread conversations.
- A Metal shader can be a conversation's background, playing behind the messages: touch and hold a `.metal` file in a conversation and choose Use as Background, or choose Copy File and paste it in the conversation's Background settings. Shaders chosen on the Mac show here too. It holds still with Reduce Motion or Low Power Mode.
- Quick Look plays `.metal` shader files and shows a still of each as its thumbnail.
- Paste in a conversation's Background settings sets a copied picture, video or Metal shader as its background, for every device.
- A group can have a lead: in Group Info, touch and hold a member and choose Make Lead. A star marks it. The lead hears your messages a moment before the other bots, and can bring in bots it already works with in another group and take members out; the group shows each change.

### What to Test

- Give a bot a tool whose service marks a tool destructive, and ask the bot to use it. Check the call shows under Approvals with what it will do and the bot's reason, that Decline leaves it undone and Approve runs it, and that the bot then says how it went.
- With the app closed, check the held call's notification comes from the Hub showing the call rather than "New reply", that Approve and Decline on it work without opening the app, that tapping it opens the call, and that the icon's number counts it until it is decided.
- Ask a bot to make you a Metal shader for a background, touch and hold the `.metal` file it sends, and choose Use as Background. The shader plays behind the conversation, on your other devices too.
- Tap a `.metal` file: Quick Look plays it. A shader that doesn't compile shows why.
- Turn on Reduce Motion or Low Power Mode: the background holds still.
- Touch and hold a `.metal` file in a conversation and choose Copy File, then open the conversation's Background settings and tap Paste: the shader becomes the background, on the Mac too.
- Copy a photo in Photos and tap Paste there: the photo becomes the background. With only text copied, Paste is off.
- In Group Info, touch and hold a member and choose Make Lead. A star marks it, and after Save the group says it now leads. Open the same group in Noodle on the Mac: it shows the same lead. Choose Remove as Lead, save, and check the star is gone on both.
- Ask the lead to bring another bot into the group, one it shares a different group with. The group shows the new member here without reopening it.

## [0.58.0] - 2026-11-18

### Changed

- An annotation on a picture can also quote text, as context sent from Noodle on the Mac does: the picture with the field outlined, then the field's text.

### What to Test

- On the Mac, tap ⌘ twice in a text field, pick a conversation kept on your Hub and send. On the phone, its annotation shows the window with the field outlined in orange, the field's text below it, and where it came from.

## [0.57.2] - 2026-11-17

### Fixed

- New Bot no longer suggests the name of a bot you already have.

## [0.57.1] - 2026-11-15

### Added

- The Help menu has Report a Bug and Request a Feature, which open a new GitHub issue with Noodle Mobile already chosen as the affected area.

## [0.57.0] - 2026-11-13

### Fixed

- Keep the conversation layout and focused message box stable when the keyboard reduces the space on a wide screen.
- Conversation list and icon previews show readable text instead of Markdown markup, including bot statuses.

### Added

- Stop a bot that is working: touch and hold it and choose Stop. Its turn ends at once and it goes back to idle; its conversation says you stopped it, and messages you send it wait for its next turn. Needs a Noodle Hub that can stop bots.

### What to Test

- On an unfolded iPhone Duo, open a conversation in landscape and tap the message box. Check the keyboard opens and stays up while typing; rotate and dismiss it, then check the layout still adapts normally.
- Ask a bot for bold text, code or a link: the list, icon and pinned previews show the words without Markdown marks; the conversation keeps its formatting.
- Ask a bot for something long, such as a long build. While its picture shows it working, touch and hold it and choose Stop: within a few seconds it stops working, and its conversation says "You stopped" and its name.
- Send it a new message: it answers that message and doesn't carry on with what it was doing.
- Touch and hold a bot that isn't working: Stop isn't in the menu.

## [0.56.0] - 2026-11-10

### Added

- See what your bots are working on. In Settings › Conversation List, set Tasks to Waiting on Me or All Open to list your bots' tasks at the top of the conversation list, with the ones waiting on you first. Tap a task to write to its bot about it; your message goes to that conversation, marked with the task, and the bot moves the task on. Tasks are hidden until you choose to show them.

### Fixed

- Keep the conversation layout stable when the keyboard takes up space on a wide screen.
- Suspending a bot no longer grays out its groups. Only that bot's face turns gray, a group keeps its color while any of its bots can answer, and the group's row no longer says the bot is paused.
- Notifications show bot messages as clean text: bold, code, link and heading markup no longer appear in banners, links show their words, and list items keep their numbers or bullets.

### What to Test

- Suspend one bot in a group of up to three: only its face turns gray, the group's other faces keep their color, and the group's row doesn't mention it. Open the group: the bar at the top still names it.
- Suspend every bot in a group: the whole group picture turns gray.
- Ask a bot for a reply with **bold** words, `code` and a numbered list while the app is in the background: the notification shows the words without asterisks or backticks, and the list keeps its numbers.
- In Settings › Conversation List, set Tasks to All Open. Ask a bot for something that takes a while, such as finding a few options to choose from: a task for it appears at the top of the list, and moves to the top, saying "Waiting on you", when it asks you to choose.
- Tap that task, write your answer and tap Send: the message appears in the bot's conversation with the task's name above it, and the bot carries on and marks the task done.
- Set Tasks to Waiting on Me: only tasks waiting on you are listed. Switch to a space without that bot: its tasks aren't listed.

## [0.55.1] - 2026-11-08

### Changed

- Conversations show when each stretch of talk began, as Messages does: a small time such as "Yesterday 05:55" over the first message, the first of each day, and any message after an hour's quiet.

## [0.55.0] - 2026-11-06

### Added

- Suspend a bot for a while: touch and hold it, choose Suspend Bot, and pick how long. It stays in the list, grayed, saying until when, and messages wait for it. Choose Unsuspend Bot to let it continue. Needs a Noodle Hub that can suspend bots.

### What to Test

- Touch and hold a bot, choose Suspend Bot › For 1 Hour: it stays in the list with a gray picture and says until when. Send it a message: it doesn't answer.
- Touch and hold it again and choose Unsuspend Bot: it answers the message you sent.
- Suspend a bot on your phone, then look at it in Noodle on your Mac: it is suspended there too.

## [0.54.0] - 2026-11-03

### Changed

- Search lists matching bots and groups first, then each message that mentions what you typed, with the words around it in bold. The Hub searches all your messages, including ones your phone hasn't loaded. A group is found by its name or by a bot in it. When what you typed is also a bot's or group's name, only the three newest mentions show until you tap Show All.

### Fixed

- Noodle Mobile on a Mac no longer quits when you click a search field.

### What to Test

- Search for a bot's name: it shows under Bots, and messages that mention it show under Messages with the name in bold. Tap Show All to see every mention.
- Search for a word someone said long ago: the message is found even if you haven't scrolled back to it.
- On a Mac, click the search field in the conversation list, Forward, Tools and a patch's file list: the app stays open and filters as you type.

## [0.53.0] - 2026-11-02

### Added

- A noodlet opened on your phone can show videos and pages from the sites it names, such as Vimeo players.

### What to Test

- Open a noodlet that embeds a Vimeo video on your phone: the video shows and plays inside the noodlet.

## [0.52.1] - 2026-11-01

### Fixed

- When the Hub cannot show a computer, browser or noodlet live, the viewer says why instead of only "The Hub could not show this."

### What to Test

- Open a Local Mac a bot shared and check its desktop shows, and that taps, scrolling and typing reach it. Needs the latest Noodle Computer on the Mac.
- Open something live while its Mac's app is closed, and check the message says what went wrong.

## [0.52.0] - 2026-11-01

### Added

- Settings › Conversation List › Show chooses the line under each name, as on the Mac: Latest Message, Description, or Status, what each bot says it is doing, or else the start of its own latest reply. Groups keep their latest message. Sort Conversations has moved beside it, at the top of Settings.
- On iPad with a keyboard, the menu bar has the Mac's menus where Noodle on iPad can do the same: Settings… (⌘,), View › Sidebar (what the line under each name shows, and the order), View › Conversation (how attachments and long messages are laid out), New Space… and Edit Spaces… in Spaces, and Help › Noodle Help. The menus' groups are separated by lines.
- Settings › Conversation List › Layout › As Icons shows bots and groups as a grid of their pictures, as on the Mac, each with its name and the line Show chooses, or why its bots wait. On iPhone the grid fills the screen; on iPad and Mac it fills the sidebar. View › Sidebar › As List and As Icons choose it from the menu bar.
- Holding a bot or group, in the list or the icon view, shows its latest messages above its menu, to read without opening it.

### Fixed

- The Call button is disabled while a bot can't take a call: its Hub is out of reach, or the bot is stopped, starting, failed or paused. Messages can still be sent for it to pick up later. A widget's call button then only opens the chat.
- The line under a name shows what was last said, not Noodle's own notices such as "Back on Claude Code".
- A phone or iPad that has just joined a Hub shows the bots and groups you haven't read on your other devices as unread, instead of counting everything already there as read.

### What to Test

- In Settings, set Show to Status and check that a bot that has set a status shows it under its name, and one without shows its own latest reply rather than your message. Set it to Description and check that each bot and group shows what it is for.
- In Settings, set Layout to As Icons. Check that every bot and group shows as a picture with its name and line, in Pinned, Unread and the rest, that tapping one opens it and holding one shows its own menu, and that a long list scrolls with no gaps.
- Let a bot fall back to another harness and come back, then check the line under its name still shows its last reply, not "Back on …".
- Hold a bot or group in the list and in the icon view. Check its latest messages show above its own menu, and that in the icon view each picture shows its own.
- With the Hub out of reach, or a bot stopped, open its chat and check the call button is greyed out while the message field still works.
- Join a Hub on a device that hasn't joined it before, while another of your devices has unread conversations. Check the same ones show as unread.
- On iPad, open the menu bar (swipe down from the top, or hold ⌘ with a keyboard). Check View › Sidebar and View › Conversation change the list and the chat as Settings does, ⌘, opens Settings, Help › Noodle Help opens the Noodle page, and the … menu beside the list has lines between New Bot and New Group, Play, and Hubs and Settings.

## [0.51.0] - 2026-10-28

### Changed

- Bots' pictures show their status as on the Mac, with less noise. A ready bot has no dot; a working one is circled by a turning arc; a stopped one, or one on a Hub that isn't connected, is greyed out. A bot waiting for Kick keeps its red dot. Groups show their status too: circled while a member works.
- A group of two shows its members' pictures diagonally across its circle, larger than before, and the borders between members' pictures are thinner on small pictures.

### What to Test

- Send a bot a message and check that its picture is circled while it works and plain once it has replied. With the Hub out of reach, check that bots' pictures are greyed out.
- Send a message in a group and check that the group's picture is circled while a member works. Check that a group of two shows both pictures diagonally and large.

## [0.50.0] - 2026-10-28

### Changed

- Noodle opens and returns to your chats without stutter. When you come back to the app, the open chat updates first and the others update together in the background. A chat no longer redraws for messages in other chats, so scrolling stays smooth while Noodle catches up.
- Noodle keeps each chat's latest 200 messages on your phone between launches. Earlier messages load as you scroll back, as before.

### What to Test

- With a long chat open, switch to another app for a minute and come back. Check that you can scroll the chat smoothly right away, and that replies sent while you were away show up, in the open chat first.
- Quit Noodle and open it again. Check that the list and the open chat show at once and then update. In a long chat, scroll back and check that earlier messages still load.
- While a bot replies in another chat, scroll the open one. Check that it stays smooth and that the list shows the reply.
- Turn on Airplane Mode, then turn it off in Control Center and come back to Noodle. Check that it reconnects right away.

## [0.49.0] - 2026-10-27

### Added

- Tap a photo or file waiting above the message field to look at it before you send it, and swipe to the others waiting with it.

### Changed

- The Shared button in a conversation now uses the same stacked-squares icon as on the Mac, instead of three dots that looked like the More button.
- Deleting a space in Edit Spaces… asks first, so a stray swipe or tap no longer deletes it. Only the space is deleted; its bots and groups stay in All.

### Fixed

- A conversation no longer goes blank when the keyboard opens. It could scroll past the latest message, leaving empty space above the message field until you scrolled back by hand.
- After you pull a list down to refresh, the Noodle wordmark goes once the list is back in place, instead of staying at the top when the refresh shows that a Hub can't be reached.

### What to Test

- In a long conversation, tap the message field: check the latest messages stay just above the keyboard, with no empty space. Close the keyboard and open it again a few times, also right after opening the conversation: check the same. Send a message with the keyboard open: check it shows above the keyboard.
- In the list, pull down slowly: check the wordmark is written as you pull. Pull down far and let go: check the word goes up with the list and never sits over the first bot or the pinned bots, during the refresh or after it. With a Hub that can't be reached, pull to refresh: check the word goes once the list is back. Do the same in Hubs. On iPad, check the same in the list on the left.
- In a chat, add a photo and a file without sending them. Tap the photo: check it opens in a preview, and you can swipe to the file. Close the preview: check both still wait. Tap the x on one: check it is taken out, and the other still opens when tapped.
- Make a space and add a bot to it. Open the space menu, choose Edit Spaces… and delete the space with its red button, then by swiping its row: check each time it asks "Delete “Name”?" and Cancel keeps it. Choose Delete: check the space is gone and the bot is still in All. On iPad with a keyboard, press Esc at the question: check the space is kept.
- Open a conversation where a computer, browser tab or noodlet was shared: check the Shared button at the top shows stacked squares, as on the Mac, and opens the shared list. Check the More buttons still show three dots.

## [0.48.0] - 2026-10-26

### Added

- Keyboard shortcuts on iPad, as on the Mac. Hold ⌘ to see them: ⌘N for a new bot, ⇧⌘N for a new group, ⌘F to search, ⌥⌘↓ and ⌥⌘↑ for the next and previous chat, Esc to close the chat, and ⌘1 to ⌘9 for your spaces. Return sends your message and Shift-Return starts a new line. Esc closes sheets, as Cancel or Done does.
- With a mouse or trackpad on iPad, right-click a message for its reactions and actions, as touching and holding it does. Right-click a bot or group in the list for its menu. Rows, pinned bots and the message field's buttons light up under the pointer.

### Changed

- On iPad, … beside the list opens a menu, as on the Mac, instead of a sheet. Settings, Hubs, a bot's or group's editor and other forms open in a sheet sized for a form instead of one as large as a page. Short sheets, such as a bot's profile in a group and Pair's, are only as tall as their buttons. The Pair button and the welcome after pairing keep an iPhone's width in the middle of the screen. Open on iPad in a noodlet's menu shows an iPad.

### Fixed

- In Play on a 13-inch iPad on its side, the menu over a game is laid out for the iPad, not for a TV.
- Resizing Noodle on iPad in Split View or Stage Manager, between the list beside the chat and the list alone, no longer closes Settings, a bot's editor or another sheet opened from the list, or drops the files waiting to be sent in the chat. Files waiting to be sent also stay when you leave a chat and come back to it, as its draft does.

### What to Test

- On iPad with a keyboard: hold ⌘ and check the shortcuts show. Press ⌥⌘↓ and ⌥⌘↑: check the chats open one after another, in the list's order. Press Esc: check the chat closes. Press ⌘F: check the search field takes your typing. Press ⌘N and ⇧⌘N: check New Bot and New Group open, and Esc closes them. With two Hubs, press ⌘2: check the first Hub's space shows. In a chat, type and press Return: check it sends; press Shift-Return: check it starts a new line. With the on-screen keyboard, check return still starts a new line.
- On iPad with a mouse or trackpad: move the pointer over the list's rows, the pinned bots and the buttons beside the message field: check each lights up. Right-click a message: check its reactions and actions show, as after touching and holding it. Right-click a row and a pinned bot: check their menus show. Touch and hold a message with a finger: check it still works.
- On iPad, upright and on its side: tap … beside the list: check a menu opens, and each item opens what it names. Open Settings, Hubs, New Bot and a bot's Edit: check each is a form-sized sheet, not a page-sized one. In a group, tap a bot's picture: check its profile sheet is only as tall as its buttons. Leave all Hubs: check the Pair button is about as wide as on an iPhone, in the middle; tap it: check its sheet is short. In Play, open the menu over a game on a 13-inch iPad on its side: check the cards look as on a smaller iPad. On an iPhone, check … still opens the sheet and these screens look as before.
- On iPad, open a chat, add a photo without sending it, and open Settings. In Split View or Stage Manager, make the window narrow, then wide again, from a third of the screen to all of it: check Settings stays open, the chat stays open beside or over the list, and the photo still waits above the message field. On an iPhone, add a photo to a chat, go back to the list and open the chat again: check the photo still waits.

## [0.47.0] - 2026-10-26

### Added

- On iPad and the unfolded iPhone Duo, your bots and groups are in a column on the left, with the pinned ones on top, and the chat you open shows beside them, as on the Mac. On the iPhone Duo the fold runs between the two, with nothing on it. A tapped notification, widget or link opens its chat there too. Folding or unfolding the iPhone Duo keeps the chat you had open.
- On the iPhone Duo's cover screen, your pinned bots and groups are in the bar on the right, under the time, instead of above the list. Tap one to open its chat, or touch and hold it for its menu. A dot marks one with unread replies, and pins that don't fit are in the bar's … menu.

### Changed

- In a wide chat, as on iPad, messages stay a readable width instead of stretching across the screen.

### Fixed

- On the iPhone Duo's cover screen, the Noodle wordmark on the pairing screen is centred above the Pair button, and short sheets, such as Pair's and the one … opens, are centred under their grabber instead of off to the left of the bar with the time.

### What to Test

- On iPad or an unfolded iPhone Duo: check the bots are in a column on the left, the pinned ones on top, and No Conversation Selected on the right. Tap a bot: check its chat opens on the right and its row is marked. Tap a notification, or a bot in a widget: check its chat opens on the right. In a group, tap a bot's picture and choose Message: check its chat opens on the right. On the iPhone Duo, check the fold runs between the list and the chat, with no text or button on it. With a chat open, fold it: check the chat stays open on the cover screen; unfold it: check it shows on the right. On an iPhone, upright and on its side, check the list and chats work as before.
- In a chat on iPad, send a long message: check it wraps at a readable width rather than across the whole chat.
- On an iPhone Duo, folded, pin three bots: check they show in the bar on the right, under the time, and not above the list, with a dot on one with unread replies. Tap one: check its chat opens. Touch and hold one: check its menu shows, with Unpin. Pin ten: check the ones that don't fit are in the bar's … menu. Unfold it, or use another iPhone: check the pins are above the list as before.
- On an iPhone Duo, folded and not paired: check the wordmark is centred above Pair. Tap Pair: check its buttons are centred in the sheet. Once paired, tap …: check its buttons are centred too. On another iPhone, check the pairing screen and these sheets look as before.

## [0.46.1] - 2026-10-26

### Fixed

- The down arrow in a conversation no longer stays over the latest message after you scroll back down to it, and it waits until you are well above the latest message, not a few lines short of it. Scrolled back down to the latest message by hand, a conversation follows new replies again. Before, it left out the room under the bar and the message field, so it thought you hadn't reached the end yet.

### What to Test

- In a long conversation, scroll up a little, less than half the screen: check no down arrow shows. Scroll up further: check it shows. Scroll back down to the latest message by hand: check the arrow hides, and a new reply scrolls into view. Do the same with the keyboard open.

## [0.46.0] - 2026-10-25

### Added

- A conversation scrolled up to older messages shows a down arrow above the message field. Tap it to go back to the latest message, and new ones follow again. It hides once the latest message shows.

### What to Test

- In a long conversation, scroll up: check a down arrow shows at the bottom right, above the message field. Tap it: check the conversation goes to the latest message, the arrow hides, and a new reply follows. Open the keyboard while scrolled up: check the arrow sits above the message field, not under the keyboard. Scroll up while a reply arrives: check the conversation stays where you are reading.

## [0.45.0] - 2026-10-24

### Added

- Send to Agent in Shortcuts sends a message, files or both to a bot or group, straight to its Hub as the share sheet does, and can open the chat after sending. The message can be left out when files are attached.
- Siri knows Noodle's Shortcuts actions, with the same phrases as on the Mac, such as "Call Scout with Noodle", "Open chat with House in Noodle" or "Send to Scout with Noodle".

### Changed

- Shortcuts' Open Chat with Agent is now Open Chat, as on the Mac, and opens a group's chat too.
- In a Hub's Users, admins have an Admin tag in the accent colour beside their name, and suspended people a Suspended tag in orange, instead of grey text after their plan.

### What to Test

- In Shortcuts, add Send to Agent, choose a group, leave Message empty and add a file: check it arrives in the group as "Sent 1 attachment" with the file. Run it to a bot with a message and Open Chat on: check the message arrives and the bot's chat opens. Run it with neither a message nor files: check it asks what to send.
- Add Open Chat and choose a group: check the group's chat opens. Run a Shortcut made with Open Chat with Agent before updating: check it still opens its bot's chat, or asks for the bot if it lost it.
- Ask Siri "Call <bot> with Noodle", "Open chat with <group> in Noodle" and "Send to <bot> with Noodle": check each works. Check Call Agent and the Agent control on the Action Button still call the bot.
- Open a Hub where you are an admin and choose Users: check admins show an Admin tag in the accent colour and suspended people a Suspended tag in orange beside their name, and the line below shows only the plan.

## [0.44.0] - 2026-10-23

### Added

- Choose how a group notifies you: touch and hold it and choose Notifications, then Default, All Messages, Mentions Only or Muted. In Mentions Only, a reply notifies you and counts on the app icon only when it names you, by your full name or your first name alone as the Hub lists you; other replies still show unread. A muted group sends no notifications, not even for your name, stays out of Unread and isn't counted on the app icon; its row shows a grey dot when there are new replies. Settings has In Groups, Notify Me For, for the groups on Default. The choices apply to all your devices. One-to-one chats always notify. A Hub that can only mute groups shows Mute and Unmute, and older Hubs show neither.

### Changed

- A bot's Harness opens a list of the harnesses under the Hub that lends them, with a profile's name under its harness, as on the Mac, instead of a menu of bare names. A bot already made lists only its own Hub's harnesses; a new bot lists every Hub's, and choosing one makes it on that Hub.

### Fixed

- A call answered in the car stays on the car's speakers. If the call was on the iPhone speaker, connecting CarPlay, Bluetooth in the car, AirPods or other headphones now moves it there, and it no longer jumps back to the phone speaker.
- Mark Up on a PDF or a document such as a Word file shows its page to mark instead of a black screen. A PDF opened on its own shows in a viewer that marks the page you scrolled to; other documents mark their first page.

### What to Test

- Open a bot's info and tap Harness: check the harnesses are listed under the bot's Hub name, each profile's name shows under its harness, the current one has a checkmark, and only that Hub's harnesses are offered. Choose another: check the row shows it.
- With two Hubs joined, tap New Bot, then Harness: check each Hub's harnesses are under its name. Choose one on the other Hub: check the Hub row follows, and the bot is made there.
- Open a PDF a bot sent, scroll to its second page and tap Mark Up: check that page shows, not a black screen, and a box dragged on it goes with the comment. Do the same with a .docx: check its first page shows. Check Mark Up on a picture still works as before.
- In Settings, choose In Groups, Notify Me For: Only When My Name Is Mentioned. Have a bot reply in a group without your name while Noodle is closed: check no notification arrives and the icon doesn't count it, but the group shows unread. Have it reply with your first name: check it notifies. Check your Mac shows the group in Mentions Only too.
- Touch and hold a group and choose Notifications, then Muted. Have a bot reply there while Noodle is closed: check no notification arrives, the app icon doesn't count it, and the group isn't under Unread but shows a grey dot. Check the group shows as muted on your Mac too. Choose Unmute: check the next reply notifies again.
- In a car with CarPlay or Bluetooth, have a bot call you and answer on the car's screen: check you hear the bot through the car's speakers, never the phone speaker. Call a bot with Speaker on, then connect CarPlay or AirPods during the call: check the call moves there and stays there.

## [0.43.1] - 2026-10-23

### Fixed

- Taps in the padding around the message text now focus the input, so the visible message field responds above and below its text too.
- Conversations keep their horizontal alignment and their last message in place as the message field grows or the keyboard moves.
- Scrolling up to read older messages stops following the newest ones immediately, instead of sometimes jumping back down.

### What to Test

- Open an empty, short or long conversation and tap near the top, bottom and left of the message field before scrolling: check the keyboard opens. Type more than six lines and check the draft scrolls inside the field.
- Scroll up through older messages, including while earlier messages load or a reply arrives: check the conversation stays where you are reading. Scroll back to the bottom and check new replies follow again. Check a long reply opens at its beginning and a message you send stays visible at the end.
- Open a long conversation and type a multiline draft, then show and hide the keyboard: check the messages stay aligned and the conversation does not scroll beyond its last message.

## [0.43.0] - 2026-10-22

### Added

- The pasta effect: penne, farfalle, fusilli and macaroni fall over a chat when a bot sends it for a moment nobody is quite sure about. Needs the Hub updated.
- Put your Hubs' spaces in order: open the space menu, choose Edit Spaces… and drag them. All stays first. The order is kept on this phone.
- Call a bot or open its chat from Shortcuts, Control Center or the Action Button: Shortcuts has Call Agent and Open Chat with Agent, which ask for the bot when it runs unless you choose one, and the Agent control calls the bot or opens its chat, as you choose when adding it. Calling a bot that can't take calls opens its chat instead.
- A bot on your Hub that waits for Kick says why at the top of its conversation and in its row, such as "Paused: recovery interrupted", with a Kick button for your own bots. Needs the Hub updated.
- A bot on your Hub that a limit holds says so the same way, with when it continues, such as "Paused: plan limit, resumes at 14:20" once you used the tokens your plan allows. Needs the Hub updated.

### Fixed

- A bot's call that iOS keeps off the call screen, as while a Focus silences Noodle, also shows as a missed call notification instead of nothing. Noodle logs each step of a call rung through Noodle Push, under Calls in Console, to tell why a call didn't ring.
- On iOS 27.1 the message field sits as low as the search in the bots list again, and with the keyboard up a conversation ends right above the field instead of leaving a gap under its last message.

### What to Test

- On iOS 27.1, open a conversation: check the message field's bottom lines up with the bots list's search. Tap the field: check the last message sits right above it with no gap, and still does after sending a message.
- Lock the phone, then right away have a bot call you: it rings on the call screen. With a Focus that doesn't allow Noodle, the missed call also shows as a notification.
- Ask a bot to send the pasta effect, then open its conversation: check pasta shapes in warm colours fall from the top and sway, once. With Reduce Motion on, check a still 🍝 shows instead.
- With two or more Hubs joined, open the space menu and choose Edit Spaces…: drag a Hub above another, then check the menu lists them in that order after All, and still does after closing and reopening Noodle. Check the Hubs can't be renamed or deleted there.
- In Settings › Action Button choose Controls, then Noodle's Agent: pick a bot that takes calls and Call. Press the Action Button, also with Noodle closed: check its chat opens and the call starts. Change the control to a bot that can't take calls: check it shows a chat bubble and pressing it opens the chat only.
- Add the Agent control to Control Center with Open Chat: check pressing it opens that bot's chat.
- In Shortcuts, add Call Agent with no bot chosen and run it: check it asks which bot, then calls it. Add Open Chat with Agent with a bot chosen: check it opens that chat without asking. Leave the bot's Hub, run it again: check it says the agent is no longer available.
- Make a bot on the Hub wait for Kick, for example by interrupting a Grok Build recovery: check its row and the top of its conversation say why, and Kick there starts it again.
- On a Hub plan with a small token limit, use it up: check the bot's row and the top of its conversation say "Paused: plan limit" with the time it resumes, and nothing is written in the conversation.

## [0.42.1] - 2026-10-22

### Changed

- Calls from your bots show in the Phone app's Recents, so you can see a bot tried to reach you even when a Focus silenced the call.

### Fixed

- The speaker button on the lock screen's call screen keeps a bot's call on the loudspeaker instead of switching back to the earpiece a moment later.

### What to Test

- Turn on a Focus that doesn't allow Noodle, lock the phone and have a bot call you: check the call shows as missed in the Phone app's Recents with the bot's name.
- Have a bot call you while the phone is locked, answer and tap Speaker on the call screen: the voice stays on the loudspeaker, the bot doesn't hear itself, and Speaker in the app matches. Tap it again to go back to the earpiece.

## [0.42.0] - 2026-10-21

### Added

- Calls from your bots ring on the phone's call screen even while Noodle is closed or the phone is away from home, with the bot's name. Answer connects the call once the phone reaches your Hub; if it can't, a notification says you missed the call. Needs the Hub, or Noodle on the Mac, updated.

### Changed

- The small Bot widget's Call button is a round green button with a phone in the bottom-right corner, which leaves the bot's picture and name more room. Turn off Show Call Button in the widget's settings to leave it out.

### Fixed

- The first message you send after opening a conversation stays in view above the message field, instead of the conversation scrolling past its end to a blank screen until you scroll it back.
- The app icon shows how many conversations have replies you haven't read, on all your Hubs, as Messages does. It counts replies that come while Noodle is closed, and goes down as you read them here or, while Noodle is still in the app switcher, on another device.

### What to Test

- Close Noodle from the app switcher, then ask a Codex bot on your Hub to call you: check the phone rings on the call screen with the bot's name, and that Answer connects the call in its conversation.
- Lock the phone with Noodle closed and have a bot call: check it rings on the lock screen and Answer works without unlocking first.
- With Noodle closed, decline a call: check it stops ringing on your Mac too, and the bot's conversation shows a Declined call card.
- With Noodle closed, answer a call on your Mac instead: check the phone stops ringing.
- Turn Wi-Fi off and use mobile data, with Noodle closed: check a bot's call still rings and connects when answered.
- Quit Noodle Hub, or turn off the Mac, and have the phone ring from a call placed just before: check Answer gives up after a few seconds with a "Missed call" notification naming the bot and the Hub.
- With This Mac as a Hub on and Noodle closed on the phone, have a bot on the Mac call: check the phone rings too.
- Add the small Bot widget for a bot that takes voice calls: check a green round phone button sits in the bottom-right corner, clear of the picture and the name, and the picture is larger than before. Tap it, also with Noodle closed: check the chat opens and the call starts. Tap anywhere else: check only the chat opens.
- Choose a bot with a long name: check the name shows on up to two lines next to the button instead of being cut short.
- Touch and hold the widget, choose Edit Widget and turn off Show Call Button: check the button goes and the name is centred under the picture. Turn it back on and check the button returns. Check widgets added before this update still show the button.
- Choose a bot that cannot take calls: check there is no button whatever the setting. Use a tinted Home Screen and dark mode: check the button can still be read. With VoiceOver, check the bot's name and "Call" with its name are read separately.
- Open a long conversation for the first time since launching Noodle, tap the message field and send a message: check your message shows just above the field, with no blank screen. Send another, and check it does the same.
- Repeat in a conversation you have already opened, with the keyboard already up, and in a short conversation.
- Leave Noodle and have two bots reply: check the app icon shows 2, and that a third reply from one of them keeps it at 2. Open one conversation and check the icon shows 1 once you are back on the Home Screen.
- With Noodle in the background, not closed from the app switcher, read a conversation in Noodle on your Mac: check the icon's number goes down and its notification leaves Notification Center.

## [0.41.0] - 2026-10-20

### Added

- Hub admins can suspend and restore regular users from their user details, keeping their plan, data and paired devices.
- Your bots on a Noodle Hub can call you when something needs you now. While Noodle is open, the call rings on the phone's call screen with the bot's name; Answer starts the call and Decline turns it down. A call you decline or miss shows as a card in the bot's conversation, with why it called. Needs the Hub updated.
- Sign in to a page in a browser you watch live with your iPhone's own fields: tap the key, pick your login from Passwords or type it, and tap Fill. Codes from Messages are offered too. Turn on Submit to send the form as well. Needs a Hub and Noodle Browser that offer it.

### What to Test

- As a Hub admin, open Users, select a regular user and turn on Suspended. Their bots stop and devices lose access. Turn it off to restore access without pairing again. Admin users cannot be suspended from a device.
- With Noodle open, ask a Codex bot on your Hub to call you (it runs messenger --call --reason "…"): check the call screen rings with the bot's name, and that Answer connects the call in its conversation, with the bot saying why it called.
- Let a call ring out, and decline another: check each leaves a Missed call or Declined call card from the bot with its reason, and that the bot writes to you instead.
- With Noodle on a Mac paired with the same Hub, answer or decline on one device: check the other stops ringing.
- Open a browser a bot shared at a sign-in page and tap the key: check the sheet names the site with a lock, and offers only the fields the page has. Pick a login from Passwords, tap Fill, and check the page shows the username and dots for the password, and is not submitted. Repeat with Submit on and check it signs in.
- On a page asking for a code sent by text message, tap the key: check the code from Messages is offered above the keyboard and fills the page's boxes.
- Fill a password without signing in and close the live view: open it again and check the password field is empty.
- On a page with no sign-in fields, tap the key: check it says none were found. With a Hub or Noodle Browser that cannot sign in, check the key does not show or the message names what to update.

## [0.40.0] - 2026-10-20

### Added

- Tap …, choose Hubs and tap your Hub: it lists all your computers and browsers on it, whichever bots have them. Tap one to change its name and description, or swipe to delete it.
- Touch and hold a file in a conversation and choose Forward… to send it to another bot or group, with an optional comment. It arrives there as your message, as if you had attached the file yourself.
- Touch and hold a text file in a conversation to Copy its text or Copy File, which pastes into other apps as the file.
- Paste a copied file into the message field to attach it, instead of its text. Long pasted text, over 12 lines or 1,200 characters, is attached as a text file, as on the Mac.
- The small Bot widget has a Call button for a bot that takes voice calls. Tap it to open the chat and call the bot straight away; tap anywhere else to open the chat as before.

### Changed

- Tap a voice message to read its transcript, with its waveform to play it and tap or drag through it. The sentence being played is marked, roughly, since it follows the time rather than the words, and tapping a sentence plays from there. Copy copies the transcript. The play button still plays and pauses, and Show Transcript, when you touch and hold the message, opens the same.

### Fixed

- Deleting a tool, computer or browser in a bot's settings asks first. It says which of your bots lose it, and that a computer moves to the Trash on the Hub or that a browser's sign-ins and history are erased for good.

### What to Test

- Tap a voice message away from its play button: check its transcript opens with the waveform and the time. Tap Copy and paste somewhere: check the whole transcript arrives.
- Play it there, and tap and drag along the waveform: check playback moves, the marked sentence follows roughly, and the message in the conversation shows the same progress once you close the transcript.
- Tap a sentence: check playback jumps to about where it is said. In a long transcript, check the marked sentence stays in view as it plays.
- Touch and hold a voice message and choose Show Transcript: check the same transcript opens.
- Open a voice message sent without a transcript: check it says "No transcript was made for this voice message." and plays.
- Open a voice message the moment it arrives, before its audio has downloaded: check the transcript shows straight away and play works once the audio is in.
- With VoiceOver, check play is its own button and the message offers Show Transcript as an action.
- In a bot's settings, open Tools, Computers and Browsers and swipe one to delete it: check a confirmation asks first and names the bots that use it. Check it says a computer moves to the Trash on the Hub and a browser's sign-ins and history are erased. Tap outside it and check nothing is deleted; delete one and check it goes.
- Tap …, choose Hubs and tap your Hub: check Computers and Browsers show with how many you have. Open each and check every one is listed with its description, or a computer's state.
- Tap one, change its name and description and tap Save: check the list shows them, and so do the bot's Computers or Browsers and Noodle on the Mac. Clear a description, save, and check it is gone.
- Swipe one to delete it: check the confirmation names the bots that use it, and that after Delete it is gone from the list and from those bots.
- With a Hub that cannot list computers or browsers, check those rows do not show.
- Touch and hold a picture or another file in a conversation and choose Forward…: check the sheet names the file and lists your bots and groups, without the conversation you are in, and that search finds them by name.
- Pick a bot or group, write a comment and tap Send: check the sheet closes, and that conversation shows one message from you with the file and your comment as its text. Check the bot answers about the file.
- Forward without a comment: check the message says "Sent 1 attachment".
- Forward a file you have not opened yet, and a large one: check Send waits while it downloads, then it goes.
- With two Hubs joined, check bots from both are listed, each with its Hub's name, and that forwarding to the other Hub works.
- Touch and hold a voice message, a comment card, a link, or a shared computer or noodlet: check Forward… does not show.
- Turn on Airplane Mode and forward a file you have opened: check the message shows Not delivered in the other conversation, and goes when you try again with the connection back.
- Touch and hold a text file in a conversation: check Copy and Copy File show, and a picture or PDF shows neither. Choose Copy and paste into Notes: check its text arrives.
- Choose Copy File and paste into the message field: check the file waits above the field with the same name, and sends. Paste it into Files or Mail: check it arrives as a file.
- Copy a file in the Files app and paste it into the message field: check it is attached, not its text.
- Paste text of more than 12 lines into the message field: check it is attached as Pasted Text.txt and the field stays as it was. Paste a short text: check it goes into the field as before. Copy a picture and paste it: check it is attached as before.
- With a bot that takes voice calls, open Noodle, then add the small Bot widget for it, or edit one you have to show it: check a green Call button shows under its name. Tap Call, also with Noodle closed: check its chat opens and the call starts, asking for the microphone the first time, as the chat's Call button does, and you hear the bot.
- Tap the widget away from Call: check only the chat opens. Choose a bot that cannot take calls: check there is no Call button. Use a tinted Home Screen: check Call can still be read. With VoiceOver, check the bot and "Call" with its name are read separately.

## [0.39.0] - 2026-10-18

### Added

- Comment on files and messages, as on the Mac. In a file's preview, tap Mark Up and drag a box around what you mean, then write or dictate your comment. Pick lines of a patch by their numbers, or select text in a text file, and choose Comment…. Long-press a message or a file in the conversation and choose Comment… to comment on all of it. Comments wait above the message field until you send your next message, which takes them to the bot. Tap one to change it. Needs a Hub that keeps comments.
- Comments from your Mac or another device show as cards with the part marked or the text quoted.

### What to Test

- Open a picture, a PDF and a text file from a conversation and tap Mark Up: check "Drag to mark an area" shows and goes once you drag, and lifting your finger opens the comment sheet with the area you marked outlined in orange. Write a comment and tap Save.
- In the comment sheet, tap the microphone and speak: check your words are added to the comment once you stop.
- Open a patch, open a file and tap a line's number, then drag down the numbers: check the lines are highlighted and Comment… opens the sheet with those lines.
- Select some words in a text file and choose Comment… from the menu over them.
- Long-press a message and choose Comment…; long-press a file and choose Comment….
- Check each comment waits above the message field with its picture and first words. Tap one to change its comment, and remove one with its ×. Leave the conversation and come back, also after quitting the app: check they are still there.
- Send a message: check the comments go with it, show as Annotation cards, and the bot answers about what you marked or quoted.
- With a Hub that has not been updated, check Mark Up and Comment… do not show and files open as before.

## [0.38.0] - 2026-10-18

### Added

- A .patch or .diff file in a conversation shows its commits and the files that changed most on its card, as on the Mac. Tap it to read the patch: a walkthrough of its commits, its files by folder with a filter, and each file's changes with line numbers. Tick files off as Viewed; this phone remembers them.

### What to Test

- Ask a bot to send a patch of a change made with `git format-patch`: check its card shows the commits, the files that changed most with the lines added and removed, and the totals.
- Tap the card: check the walkthrough lists each commit with its message and the files are grouped by folder. Tap a file: check its changes show with line numbers, added lines in green and removed ones in red, and long lines wrap.
- Tick some files as Viewed with their circle or by swiping, then close the review and open it again, also after quitting the app: check they are still ticked, and the eye button hides them.
- Type part of a file's name in the search field: check only matching files show.
- Send a .diff file that is not a patch, such as plain text: check it opens in Quick Look as before.

## [0.37.0] - 2026-10-17

### Added

- Home Screen widgets for your bots. Bot shows the one you choose, with its picture and name, also on the Lock Screen. Bots shows the bots of All or of a space you choose. Tap a bot to open your chat with it.

### Changed

- Tapping a notification opens its conversation even when another space is shown.

### Fixed

- A bot's profile in a group shows Reply, Message, Call and Edit as matching rounded buttons on one line, instead of uneven ovals with Message split over two lines, and they sit right under a short description.
- Groups suggested in the share sheet show their bots whole inside the round picture, instead of with their edges cut off.
- Noodle reconnects to your Hub within seconds after you switch between Wi-Fi and mobile data, turn off airplane mode or come back to the app, instead of sometimes staying unable to connect for a long time. A slow or patchy connection no longer keeps new messages from arriving while older conversations load, and a connection that goes silent is noticed and replaced.
- When your Hub can't be reached, a bar above your chats says so and keeps retrying, with Try Again to retry at once. Not Connected has Try Again too.

### What to Test

- With the app open, turn on airplane mode for a few seconds, then turn it off: a bar says Noodle can't reach your Hub, then goes away within a few seconds, and new messages arrive.
- Switch between Wi-Fi and mobile data with the app open, and again with it in the background before coming back: new messages arrive within seconds without closing the app.
- With the Mac your Hub runs on asleep or its Hub quit, open the app: the bar shows above your chats. Tap Try Again, then wake the Mac or open the Hub: the bar goes away and new messages arrive.
- On a weak connection, such as one bar of mobile data, open the app: new messages still arrive while the conversations catch up.

- In a group, tap a bot's picture with no description, then one with a long description: the four buttons are the same size with one-line titles, sit just below a short description, and a long description scrolls.
- Send a message in a group with two bots and one with three, then share a photo from Photos: both groups' suggestions show every bot whole inside the circle. Suggestions update after the next message in each group.
- Open Noodle, then add the small Bot widget to the Home Screen; check it shows your first bot. Touch and hold it, choose Edit Widget, pick another bot, and check its picture and name show. Tap it; check Noodle opens that bot's chat.
- Add Bot to the Lock Screen and choose a bot; check its picture shows and tapping it opens its chat.
- Add the medium and large Bots widgets; check they show the bots of All, pinned ones first, and the large one says All above them. Edit one, choose a Hub and then a space you made, and check only that space's bots show. Tap a few bots; check each opens its own chat, also when a different space is shown in Noodle.
- In Noodle, rename a bot, change its picture, pin one in a space and archive another; check the widgets follow within a few seconds. Delete the space a widget shows; check it asks you to choose another.

## [0.36.0] - 2026-10-17

### Added

- In a group, tapping a bot's picture beside its messages shows its profile from the bottom of the screen, with Reply, Message, Call and Edit, as on the Mac.
- Settings › Sort Conversations, as on the Mac: newest first, unread first, or unread bots and groups in an Unread section at the top. Pinned ones stay in their circles.

### Changed

- The bot editor has a Description field and a Backstory section, as on the Mac. Its picture opens the picture editor without a row arrow.
- Image Generation is now listed under the bot's Tools, as on the Mac, and switches on or off as soon as you tap it.
- Group Info lists the group's bots first, so you can remove one without hunting, then the bots in the space you are viewing, then the rest. Rows stay put as you tick and untick them.

### Fixed

- The screen stays on while you dictate a voice message and it is transcribed, instead of dimming and locking.
- Sending a message or voice message keeps the conversation at its end, instead of leaving a gap below it or scrolling past it to a blank screen.

### What to Test

- Set Auto-Lock to 30 seconds, start a voice message and keep talking for over a minute; check the screen never dims, and dims again as usual after you send or cancel it.
- In a group, tap a bot's picture beside its messages; check its profile slides up with its picture, name, status and description.
- Tap Message; check the bot's own conversation opens, and Back returns to the group.
- Tap Reply; check the message field starts with the bot's name.
- With a bot that can take calls, tap Call; check the call starts and its conversation opens with the call bar.
- Tap Edit on your own bot; check its editor opens. For a bot someone shared with you, check there is no Edit.
- In Settings, set Sort Conversations to Unread First; have a bot that is lower in the list reply, and check it moves to the top, then stays in its usual place once you have read it.
- Set it to Unread Section; check unread bots and groups appear under Unread, the rest under Others, and that the Unread section goes away once everything is read.
- Edit a bot; check its picture has no arrow beside it and tapping it opens the picture editor. Fill in Description and Backstory, tap Save, then reopen the bot and check both were kept.
- Open the bot's Tools and tap Image Generation; check a tick appears straight away and the Hub's image model shows beneath it. Go back, tap Save and reopen the Tools; check the tick is still there. Tap it again to switch it off.
- Choose a space you made, open a group's Group Info and check its members are at the top, then the space's other bots, then the rest, each by name.
- Tick and untick a few bots; check no row moves until you close and reopen Group Info.
- In All, check members come first and every other bot follows by name.
- In a long conversation, send a few messages and voice messages, with the keyboard up and down; check each time the conversation ends just above the message field, with no gap and no blank screen.

## [0.35.0] - 2026-10-16

### Added

- Noodle is in the share sheet: send a screenshot, photo, video, file, link or text from any app to a bot or group, with a message.
- The bots and groups you talk to most recently show at the top of the share sheet, as in Messages, ready to send to in one tap.

### Changed

- Inline code in messages is a little smaller and dimmer, so it sits more quietly in the text.
- Reply notifications show the bot's picture, and a group's notification names the group and the bot that replied.

### What to Test

- Ask a bot for a reply with inline code, such as a file path; check the code is slightly smaller and dimmer than the words around it in light and dark mode, and still readable in your own blue bubbles.
- Take a screenshot, tap its thumbnail, tap Share and choose Noodle; pick a bot, add a message and tap Send. Check the screenshot and message arrive in the conversation.
- Share several photos from Photos, a page from Safari and a PDF from Files to a bot and to a group; check each arrives with its name.
- After sending to a bot a few times, open the share sheet again; check the bot shows in the top row with its picture, and tapping it opens Noodle's share sheet with that bot already chosen.
- Get a reply while Noodle is closed; check the notification shows the bot's picture, and a group's reply shows the group's name and the bot.
- Leave a Hub; check its bots stop showing in the share sheet.

## [0.34.0] - 2026-10-16

### Added

- Settings > Long Messages can split long replies into a bubble per paragraph, or into short chunks that keep a lead-in with its list.

### What to Test

- Switch Long Messages between Together, Paragraphs and Chunks; check a long reply breaks up as described, reactions sit on its first bubble and Copy copies the whole message.

## [0.33.0] - 2026-10-15

### Changed

- The background picker offers 40 gradients in place of four, from pastels to neutrals, as a grid of round swatches. Gradients are no longer dimmed, so they show their true colours.
- The starter team made on your first Hub wear drawn faces that suit their names, in place of icons.
- Bot Picture shows a Picture or Symbol switch, with only that choice's options beneath it, in place of Use Symbol Instead. Switching to Symbol and back keeps the picture, and Create Image reads Edit Image when there is a picture to start from. Editing a picture no longer adds the bot's name and description to your prompt.

### What to Test

- In a bot's Bot Picture, switch between Picture and Symbol; check the preview follows, the picture comes back after switching to Symbol and back, and saving keeps the one showing.

## [0.32.0] - 2026-10-14

### Added

- A new bot starts with a name and a drawn face that suits it, and the button beside the name tries another name with another face, until you choose a picture. Bot Picture also has Choose Face to pick from all of them.

### Fixed

- Pictures and videos in conversations can be saved to Photos from the share menu, not only to Files.

### Changed

- Calls show on the iPhone's call screen, keep going when the phone is locked, and can be muted or ended from the Lock Screen and from headphones.
- A call's audio goes over your Hub connection, and the Hub connects to the bot's voice. This needs the Hub update released alongside.
- A new bot introduces itself as soon as it is ready, without waiting for you to write. The starter team introduces themselves in their group instead of answering a greeting sent in your name. This needs the Hub update released alongside.

### What to Test

- Call a bot, lock the phone and keep talking; check the call goes on, the Lock Screen shows it, and Mute and End there work.
- During a call, turn Speaker on and off a few times; check the bot hears you and you hear it each time, with no echo of the bot on the loudspeaker.
- Call a bot with AirPods connected; check you hear the bot in them and it hears you.
- Mute and unmute from the call bar and from the call screen; check both show the same state and the bot stops hearing you while muted.
- Touch and hold a picture in a conversation, choose Share, then Save Image; allow access when asked and check the picture is in Photos.
- Make a new bot; check it says hello in its conversation within a few moments, before you write anything.
- Pair with a Hub where you have no bots yet and tap Continue on the team; check each of the three introduces itself in the Team group and no message appears from you.
- Make a new bot; check it starts with a name and a face, and that tapping the arrows beside the name changes both, with a woman's face for a woman's name and a man's for a man's.
- In a bot's Bot Picture, tap Choose Face and pick one; check the bot shows it after saving and keeps it.

## [0.31.0] - 2026-10-13

### Added

- Organize in a bot's settings asks an idle bot on your Hub to tidy its own files, as on the Mac. The bot sends a short note on what changed.

### Changed

- Pictures in conversations show at once when scrolled back into view, and shared noodlet, browser and computer cards keep their last picture after the app restarts.
- Files downloaded from your Hub are no longer included in iPhone backups, and the least recently viewed are removed once they take more than 512 MB; they download again when opened. Files of messages not yet sent stay in backups.
- Pictures, videos and PDFs in conversations show from small previews your Hub makes; the whole file downloads only when you open, share or use it as a background. This needs the Hub update released alongside.
- A web page linked in several conversations is previewed once.
- When a noodlet you played before has a large update, the version you have starts at once and the new one downloads meanwhile, with its progress shown at the top. For a small update, Play Previous Version sits below the download progress instead of over it. This needs the Hub update released alongside.

### What to Test

- Open an idle bot's settings, tap Organize, and check the bot replies with a short note on what it tidied. While the bot is working, check Organize is dimmed.
- Scroll a conversation with many pictures up and back down; check pictures appear without a spinner the second time and scrolling stays smooth.
- Quit the app and open a conversation with a shared noodlet, browser tab or computer; check its card shows its picture straight away.
- In a conversation with a large photo, a video and a PDF from a bot, check each shows a picture quickly; tap each and check it opens in full, and share one from its menu.
- Open a large noodlet game you played before after the bot changed it; check the old version starts straight away, "Downloading new version" shows its progress at the top, and "New version ready for next time" follows. Do the same with a small noodlet, in portrait and sideways; check Play Previous Version shows below the progress and never over it.

## [0.30.2] - 2026-10-12

### Fixed

- Wrapped text in message tables no longer overlaps adjacent rows.
- Table header backgrounds no longer overlap the first row after reducing the text size.

### What to Test

- Open a table with long cells and check that each row has enough space for its text, including at larger text sizes.
- Increase and then reduce the text size with a table open; check that the grey header background shrinks with the headings.

## [0.30.1] - 2026-10-11

### Added

- While a changed noodlet downloads again, Play Previous Version plays the one already on the phone; the new one keeps downloading, says when it is ready, and opens next time.

### What to Test

- Open a large noodlet game, have its bot change it, open it again, tap Play Previous Version while it downloads, and check the old one plays. Keep playing until "New version ready for next time" shows, then close it, open it again and check the new one starts without downloading.

## [0.30.0] - 2026-10-11

### Added

- Image Generation in a bot's settings lets it make pictures with the Hub's image models, and shows the model it would use.

## [0.29.0] - 2026-10-10

### Added

- Settings > Downloaded Noodlets lists the noodlets kept on the phone with their sizes, to delete one or all of them and free up space. A deleted noodlet downloads again the next time it opens.

### Changed

- Noodlet games can put Shift, Control and Alt on controller buttons, and let a button press a key the stick also uses, such as gas on a trigger while the stick steers.
- A noodlet the Hub is preparing says "Packing files" while it loads.

### Fixed

- A noodlet downloading from the Hub keeps the phone awake, and if the connection drops, as when the phone is locked, it carries on from where it stopped instead of failing.
- Sound in noodlets that play it through an audio worklet, as many web games do, now plays instead of failing to start.

### What to Test

- Start a large noodlet game, lock the phone while it downloads, unlock it, and check the download finishes.
- Open a noodlet game with sound and check you hear it.
- Play a noodlet game with a controller and check every button and both sticks do what the game shows.
- Open a noodlet that runs on the Hub and check it says "Packing files" while the Hub prepares it.
- In Settings, open Downloaded Noodlets, check the sizes look right, delete a game by swiping, then open it again and check it downloads and plays.

## [0.28.0] - 2026-10-10

### Added

- Noodlets can be games exported for the web by engines such as Godot, Unity and Emscripten, including ones that run on several threads on iOS 27 and later.
- While a noodlet comes from your Hub, its screen says what is happening: Preparing on Hub, then how much has downloaded, Unpacking and Starting, and fades into the noodlet once it has drawn.

### Changed

- A noodlet can download up to 1 GiB from the web in one request, up from 16 MiB.

### What to Test

- Open a few noodlets you already have, including games, and check they look and play as before.
- In a noodlet that loads things from the web, check they still load.
- Open a large noodlet for the first time, or after it changed, and check the screen shows its download progress.

## [0.27.0] - 2026-10-09

### Changed

- Edit Spaces… in the title menu puts your spaces in any order by dragging, renames them and deletes them, replacing Rename Space… and Delete Space. The order follows you to your other devices.

### Fixed

- Changes made just as the app connects to a Noodle Hub, such as a conversation pinned on another device, are no longer missed.
- Games that read game controllers directly work on a TV: the controllers no longer stop when the game moves from the phone to the TV.

### What to Test

- With a game controller connected, open a game that supports controllers and show it on a TV: the controller plays the game there, sticks and all, and a second controller adds a second player. Press View: the menu opens and the game doesn't react. Bring the game back to the phone: the controllers keep working, one player per controller.

## [0.26.0] - 2026-10-08

### Changed

- Talking to a Noodle Hub is quicker: the app keeps one connection open and sends everything over it, instead of connecting again for every request. Live views keep a connection of their own.
- Games can read game controllers directly, as they do in Safari: analog sticks, every button, and several controllers for several players. Such a game no longer gets each press twice, as a key as well.
- Games run faster on the phone and on a TV: they draw at most what a games console does, 720p on an iPhone and 1080p on an iPad or a TV, scaled up to fill the screen.

### Fixed

- While a full-screen game loads, Done and the buttons beside it stay in the top corners instead of starting in the middle and jumping out.

### What to Test

- Open a heavy 3D game noodlet: it runs smoother than before and still fills the screen. Show it on a TV: it fills the TV and stays smooth. Text and buttons outside the game look as sharp as before.
- With a game controller connected, open a game that supports controllers, such as one made for several players: press a button: one player joins, not two. Connect a second controller: a second player can join. Show the game on a TV: the controllers keep working.
- A game played only with keys still plays with a controller as before.
- Open a full-screen game: while it loads, Done and the buttons are already in the top corners and stay there.
- With the latest Noodle Hub, open several conversations one after another: each opens quicker than before. Leave the app for a minute, come back and open another: it still opens. Restart the Hub, wait a moment, and open a conversation: it opens without hanging.

## [0.25.0] - 2026-10-08

### Added

- A noodlet, run on the phone or watched live from a Hub, says in its top right corner when it is still starting or too busy to respond.
- When your phone is joined to your Mac, you can share the Mac's bots with people on the Noodle Hubs the Mac joined. Edit the bot and tap Sharing, or Sharing on a Hub's name when the Mac joined several.
- Chat effects: confetti or fireworks a bot sends play when you open its conversation, within a day, on whichever of your devices shows it first.
- Play: tap … and choose Play to turn the phone into a games console. It shows every noodlet your bots shared, on all your Hubs, with games first. With a TV connected by Screen Mirroring or a cable, the console shows on the TV and the phone becomes its controller; a game controller steers it too.
- Joining your first Hub welcomes you with a team of three bots, as Noodle does on the Mac: a personal assistant, a developer and a researcher, with their own group. They use what your plan on the Hub lends, so there is nothing to set up, and Continue says hello to them in their group.

### What to Test

- Open a large game noodlet: "Starting…" shows in the top right corner until it first draws. If it then freezes while it loads, "Not responding" shows until it moves again. Watched live from a Hub, the same notices show.
- With your phone joined to your Mac (Settings → Hub → This Mac on the Mac), and the Mac joined to a Noodle Hub with other people on it, edit one of the Mac's bots on the phone: Sharing shows. Tap it, tap a person: the bot shows for them on that Hub, and in Edit Bot on the Mac.
- With the Mac joined to two Hubs, Edit Bot on the phone shows Sharing on each Hub's name, each with that Hub's people.
- Ask a bot on a Hub to celebrate with confetti while the app is closed, then open its conversation: the confetti plays once. Open the same conversation on your Mac or iPad afterwards: it does not play again. Ask for fireworks with the conversation already open: they play straight away.
- With Reduce Motion on (Settings → Accessibility → Motion), the effect shows as a still 🎉 or 🎆 instead.
- Bots kept on a Noodle Hub show Sharing as before.
- Tap … and choose Play: the Noodle wordmark writes on, then the noodlets your bots shared show as cards, newest first, including ones shared long ago. The cards are stacked, the chosen one in front and the rest turned away to each side. Tap a side card to bring it to the front, tap the front one to play. Swipe through the stack. Done closes it.
- Every game noodlet shows under Games, including ones never opened on this phone (needs the latest Noodle or Noodle Hub). Tap Games or Noodlets at the top to switch between them; up and down on a controller switch them too.
- With Screen Mirroring to a TV on, choose Play: the console shows on the TV and the phone shows a d-pad and an A button to move and play. Start a game: it plays on the TV with the phone as its controller. Close it from the controller's View button menu, or Done: you are back at the console, still on the TV.
- With a game controller connected, steer the console with the d-pad or left stick and play with A, on the phone or the TV. While a noodlet started from Play is open, the controller's View button shows the same stack over it, ending with Home: choose another to switch, Home to go back, View or B to carry on. Opened from a conversation, the View button shows its usual menu.
- The phone stays awake and sideways while the console is open, and turns freely again after Done.
- On a phone with no Hub, pair with a Hub where you have no bots: the wordmark rises, three bots come in one by one with their names and roles, then Continue opens their Team group with your hello, and they answer.
- Pair with a Hub where you already have bots, or pair a second Hub: there is no welcome and no new bots.
- On a Hub whose plan lends no harnesses, the welcome says so, and Not Now shows the list.
- Turn on Airplane Mode while the team is being made, then off again: Try Again finishes the same team without making any bot twice.

## [0.24.0] - 2026-10-07

### Added

- Make your own spaces with any bots and groups from all your Hubs. Tap the title and choose New Space, or touch and hold a conversation and choose Spaces, which also adds it. Each space keeps its own pins, and bots and groups made in a space join it. Your spaces are the same on your iPhone, iPad and Mac through iCloud.

### What to Test

- Tap the title, choose New Space and name it: the empty space shows. Touch and hold bots from two different Hubs, choose Spaces and tick the space: both show there, and nowhere else changes. Pin one in the space: it is pinned there only, not in All or in its Hub's space.
- In your space, make a new bot or group: it shows in the space. Untick a pinned bot under Spaces: it leaves the space and its pin there.
- Tap the title for Rename Space and Delete Space. Deleting asks first, and its bots and groups stay in All. Quit and reopen the app: it opens on the same space with its members and pins.
- Signed in to the same iCloud account on two devices, make a space on one: it shows on the other, with its members and pins, within moments (on the Mac, once you switch to Noodle). Rename, change and delete it on either side: the other follows.

## [0.23.0] - 2026-10-07

### Added

- Tap the title to choose All, or one joined Hub's space with only its bots and groups. Pins in a Hub's space are kept on the Hub, so they are the same on all your devices; pins in All stay on this phone.
- In a Hub's space, New Bot and New Group start on that Hub, so they show there. You can still choose another Hub.

### Changed

- The bots and groups of every Hub you joined share one list. Hubs no longer switches between them: tap a Hub there for its details.

### What to Test

- Join two Hubs: both Hubs' bots and groups show in one list, each marked with its Hub. In ••• > Hubs, tapping a Hub opens its details, and there is no Show All Hubs Together.
- Tap the title and choose a Hub: only its bots and groups show, without the Hub's name on each row. Pin one there: it shows pinned in that Hub's space in Noodle on the Mac too, but not in All. Unpin it on the Mac: it unpins on the phone. Pins made in All stay on the phone only. Quit and reopen the app: it opens on the same space with its pins.
- Pin two bots in a Hub's space: they keep the order you pinned them in, on the phone and on the Mac, whichever has the newer message. Leave the Hub and join it again: the space and its pins come back.
- Join a Mac through its Settings → Hub and choose its space: the Mac's pins show, and pinning or unpinning on either side shows on the other.

## [0.22.0] - 2026-10-06

### Added

- Tables in messages show as a card between the text around them. Tap it to open the whole table in a sheet, tap a column header to sort it, and copy or share the table as CSV. Notifications, pinned bubbles and the chat list leave tables out.
- Settings has Haptics for On-Screen Controls, off by default. When on, the on-screen game controls tap as you press a button and tick as a d-pad or stick moves to a new direction.

### Fixed

- Switching Speaker repeatedly during a call no longer leaves extra microphones running or applies an earlier switch after a later one. Ending a call also releases microphones that finish starting afterwards.
- Mute chosen while a call connects stays on when the microphone starts.
- Calls keep their microphone and sound when opening or closing a noodlet, playing a voice message, or leaving a conversation.
- The call timer and connected chime wait for the phone's voice connection and playback to be ready. A playback failure ends the call with an error instead of leaving it silently connected.

### What to Test

- Ask a bot for a table, for example "compare three phones in a table". The table shows as a card with its column names and row count, between the text around it. Tap the card: the whole table opens in a sheet. Tap a column header to sort it, again to reverse, a third time for the original order. Copy as CSV and Share CSV are in the sheet's menu.
- Lock the phone and have a bot reply with a table: the notification shows the text around the table, or "Sent a table" if there is nothing else.
- Start a Codex call and immediately tap Mute: the bot must not hear you until you unmute.
- Switch Speaker on and off several times, then speak: the bot should hear one voice and the final speaker choice should apply. End the call while it is connecting or switching speakers: the microphone indicator should turn off.
- During a call, play a voice message, open and close a noodlet, and visit another conversation: the call should keep hearing you and playing the bot's voice.
- Check that the timer and connected chime start only once the phone's voice connection is ready; a playback failure should end the call with an error.
- Turn on Settings > Haptics for On-Screen Controls and play a noodlet game with on-screen controls: each button press taps, a softer tap on release, and sliding along the d-pad or stick ticks on each new direction. Turn it off: nothing is felt.

## [0.21.0] - 2026-10-05

### Added

- You can call your Codex bots on the Hub, and Codex bots shared with you: tap the phone in a conversation's top bar and talk things through. The bot answers aloud and works on what you ask. Calls start on the earpiece, where the bot sounds clearest; Speaker switches to the loudspeaker. A bar at the top shows the call's time with Speaker, Mute and End, and the conversation stays open, so you can type and share files while you talk; the call hears about them. What is said shows in the conversation as short transcript blocks; tap one to read all of it. Each bot's voice is chosen under Voice in its editor, with a sample of each to hear.

### What to Test

- Open a conversation with one of your Codex bots and tap the phone. Allow the microphone. After a short wait you hear a chime and the bar starts counting: ask the bot something and hear it answer.
- During the call, type a message or share a photo. The bot hears about it, and the transcript splits around it in the conversation.
- The call starts on the earpiece: hold the phone to your ear and the bot sounds clear. Tap Speaker: it moves to the loudspeaker without the bot hearing itself, though it sounds more like a phone line. Tap Speaker again to go back.
- With AirPods connected, the bot sounds clear in them.
- In a Codex bot's editor, tap Voice: tap each voice to hear it, pick one and save. The next call uses it.
- Tap Mute: the bot stops hearing you. Tap End: the call ends and its card shows how long it lasted.
- Lock the phone during a call: the call should keep going.
- Call a Codex bot someone shared with you: it works the same, and the call shows only in your conversation with it.
- Bots on other harnesses show no phone.

## [0.20.0] - 2026-10-05

### Added

- Your picture on a Hub can be changed: tap it in that Hub's details, under Hubs. Take a photo, choose one or create an image, or pick a symbol or your initials on a colour. Everyone on the Hub sees it, and Sharing in a bot's editor and an admin's Users list show each person's picture.

### Changed

- Sharing in a bot's editor shows everyone on the Hub as pictures to tap, with a line saying who can talk to the bot. The Sharing row says how many people the bot is shared with.

### Fixed

- Noodlets a bot shares show their own names in the conversation, under Shared and in the game menu, instead of all being called Noodlet.

### What to Test

- Open ••• > Hubs, tap ⓘ beside the Hub, then tap your picture. Take a photo: the camera lets you fit it into a square. Tap Done; the new picture shows at once, and on your other devices within a minute.
- Pick a colour and a symbol, then your initials, tapping Done each time. On someone else's device on the same Hub, open Sharing in one of their bots' editors: your picture matches.
- As an admin, open Users in the Hub's details: each person shows their picture, or their initials if they chose none.
- Open a Hub bot's editor and tap Sharing: tap someone's picture to share the bot with them and again to stop; the line under the pictures says who can talk to the bot, and the Sharing row shows the count.

## [0.19.0] - 2026-10-04

### Added

- Bots on a Hub can be shared with other people on it, from Sharing in the bot's editor. Each person talks with the bot in a conversation of their own. A bot someone shared with you is for talking with only: it cannot be edited or archived, and is not offered for groups. Tapping its name, or Change Background… when holding its row, sets your conversation's background.
- Admins of a Hub can manage its users from the phone: Users in that Hub's details, under Hubs, lists everyone. Add someone with +, and tap a person to change their plan and whether they can pair devices, rename them, invite or remove their devices, or remove them. Admins are listed but changed only on the Hub.
- Games can show a thumbstick on the screen instead of a d-pad: its knob follows your thumb, and it steers in eight directions like the d-pad.

### Changed

- Leave Hub also removes the phone from the Hub's devices. The Hub is gone from the phone at once; if it cannot be reached, the phone tells it the next time it can.

### What to Test

- Leave a Hub: it disappears from Hubs at once, and the phone disappears from Users on the Hub, also when the Hub was off while you left and is turned on later.
- On the Hub, turn on Admin for yourself in Settings > Users. On the phone, open ••• > Hubs, tap ⓘ beside the Hub, then Users: add someone, invite a device for them, change their plan, then remove them.
- Without Admin, Users does not appear.
- On the phone, open a Hub bot's editor, tap Sharing and tick someone else on the Hub. On their device the bot appears; they can talk with it, tapping its name offers only its background, and holding its row offers Pin and Change Background… Untick them: the bot disappears from their device.
- Ask a bot for a twin-stick shooter played with thumbsticks and open it on the phone: both sticks show as rings with a knob that follows your thumb and springs back when you let go, and the ship moves and aims in eight directions.

## [0.18.0] - 2026-10-03

### Added

- While a game plays on the TV and a game controller covers all its buttons, the phone shows the connected controllers and their batteries instead of a blank screen.
- In a noodlet, the controller's View button (Create on PlayStation, − on Switch) shows the conversation's other noodlets, on the TV while it plays there: move with the d-pad or stick, press A to switch to one, or choose Close Game. B or View again goes back to the game.

### Changed

- Profiles under ••• in the chat list is now Hubs, as it lists the Hubs you joined.

### Fixed

- The phone no longer dims and locks while a game controller is connected to an open noodlet, or a game plays on the TV: controller presses do not count as touches, so it used to go to sleep mid-game.
- Games make sound in Silent Mode, as videos do. They were silent with Silent Mode on, on the phone and on the TV.
- Games play on the TV on iOS 27: with Screen Mirroring on, Show on TV said no TV was connected and the TV kept mirroring the phone. Until a game is open, the TV now mirrors the phone as usual. Needs iOS 27.
- Noodlets run on the phone have sound: a game played with the on-screen controls was silent, as was any noodlet with the ring switch set to silent. Music playing in another app carries on alongside.

### What to Test

- Turn on Screen Mirroring and open a game noodlet: it plays on the TV, and the phone turns sideways and shows only the controls.
- Tap Show on iPhone: the TV mirrors the phone again and the game carries on there without starting over. Tap Show on TV: it goes back to the TV.
- Close the game: the TV mirrors the phone again.
- Open a game the Hub streams: it plays on the TV the same way.
- With a game on the TV, press a button on a paired controller: the phone shows the controller, its logo and its battery. Disconnect it: the on-screen controls come back.
- In a conversation with several noodlets, open one and press a paired controller's View button: the noodlets show over it, on the TV while it plays there. Pick another with A: it opens on the TV without touching the phone. Open the menu again and choose Close Game: the game closes and the TV mirrors the phone. Press B in the menu: the game carries on.
- In that menu, each noodlet shows its picture and name, as in the conversation.
- Play a game with only a controller for a few minutes without touching the phone: the screen stays on. Close the game: the phone dims and locks as usual again.
- Turn Silent Mode on and play a game with sound: you hear it on the phone, and on the TV while casting.
- With the ring switch set to silent, open a noodlet with sound on the phone and play it with the on-screen controls only: you hear it. Play music in another app first: both play together, and the music carries on after you close the noodlet.
- In the chat list, tap ••• and choose Hubs: it lists the Hubs you joined, each with your name on it.

## [0.17.0] - 2026-10-03

### Added

- Play games on a TV: with Screen Mirroring on, or a TV connected by cable, a noodlet with game controls plays full screen on the TV and your phone becomes its controller. Show on TV and Show on iPhone move it between the two.

### What to Test

- Turn on Screen Mirroring to an Apple TV or AirPlay TV: the TV shows the Noodle wordmark instead of a copy of the phone.
- Open a game noodlet: it plays on the TV, and the phone turns sideways and shows only the controls. Play a little: the TV answers the phone's buttons.
- Tap Show on iPhone: the game comes back to the phone without starting over. Tap Show on TV: it goes back to the TV.
- Close the game: the TV shows the wordmark again. Stop Screen Mirroring with a game open: the game carries on on the phone.
- Open a game the Hub streams: it plays on the TV the same way, sharp at the TV's size.
- With no TV connected, tap Show on TV: it says how to connect one.
- With a game controller paired to the phone and a game on the TV: press a button on it and the phone hides the controls the controller has.

## [0.16.0] - 2026-10-03

### Changed

- A conversation's background is kept on the Hub, so it is the same on your phone and your Macs, and a background video chosen on a Mac plays here too. Backgrounds chosen on this phone before are gone. Needs the matching Noodle Hub, or Noodle on a Mac serving as a Hub.

### What to Test

- Choose a photo as a conversation's background: the same conversation on the Mac shows it within a few seconds. Change it on the Mac to a gradient: the phone follows.
- On the Mac, choose a video as a conversation's background: it plays, silently, behind that conversation on the phone. With Reduce Motion on, the phone shows a still picture.

## [0.15.0] - 2026-10-03

### Added

- Archive a bot or group by touching and holding it in the list: it keeps everything but stops running and leaves the list, for all your devices. Bring it back from Archived in the Hub's profile, under Profiles. Needs the matching Noodle Hub, or Noodle on a Mac serving as a Hub.

### What to Test

- Touch and hold a bot, choose Archive Bot: it leaves the list. In a group with it, its picture leaves the group's and it is no longer offered after @.
- Open Profiles and the Hub's details, then tap Archived: the bot is in the list. Tap Unarchive: it is back among your chats and answers again.
- Archive every bot in a group, then open the group: the message field says every bot in it is archived and cannot be typed in.
- Archive a group, then unarchive it from the Hub's profile: its messages are all still there.
- In Archived, tap a bot or group: its conversation opens to read, and the message field says it is archived.

## [0.14.0] - 2026-10-02

### Changed

- … in a conversation opens a Shared sheet with titles and previews for choosing a computer, browser tab or noodlet.
- Create Image in a bot's picture starts from an avatar portrait with the bot's name and description, instead of an empty Image Playground.
- Create Image in a bot's picture opens on Illustration and no longer suggests people from Photos, as on the Mac.
- Create Image for a background opens on Illustration, starts from the photo in use, no longer suggests people from Photos and makes an image the shape of the screen instead of a square, as on the Mac.

### What to Test

- In a conversation with shared noodlets, tap …: Shared shows their titles and previews; tap one to open it. Update the Hub too to get noodlet titles.
- Open a conversation and tap the message field: the field sits a little above the keyboard, not on it, and drops back level with Search when the keyboard goes.
- Scroll a long conversation to the end, go back to the list and open it again: it opens at the end, the last message just above the message field.

### Fixed

- Shared noodlets showed only “Noodlet”, making them impossible to tell apart.
- With the keyboard up, the message field sat right on the keyboard.
- A conversation could open short of its end or past it, even when you had left it at the end.

## [0.13.0] - 2026-10-01

### What to Test

- Open a conversation: the message field sits at the same height as Search in the list of bots.
- Tap More in the list of bots: New Bot shows a person with a plus, like New Group shows people.
- In a conversation where a bot shared a computer, browser or noodlet, tap … at the top: each one shows once, newest first, and opens live from there.
- Tap a bot's name at the top of its conversation: New Session is near the bottom of its settings, and Kick too when the bot has failed.
- Touch and hold each pinned bot or group in turn: each shows its own menu, Edit Bot for a bot and Edit Group for a group.
- React to one of your own messages and to a bot's: the reaction sits on the top right corner of both.
- Pair with a Hub whose Mac is asleep, or with Wi-Fi off: tap Help Me Connect under the message and check that Your Hub shows which ways answer and the suggestions fit, then wake the Mac or turn Wi-Fi on and tap Try Again.
- Pair with a Hub whose Mac is asleep: the Pair button shows which Hub it is connecting to, says Still trying after a few seconds, and Cancel stops at once. Do the same from Add Hub in Profiles.
- Turn off Local Network for Noodle in Settings and pair again: Help Me Connect asks you to turn it on, and Open Settings goes straight there.
- Open a Hub noodlet that uses the camera or your local network: it asks once, then not again. Settings lists it; swipe it away and it asks the next time.
- Ask a bot to share a web page as a link: it shows the page's picture, title and site, like a link in a message, and tapping it opens the page.
- In a bot's settings, add a new computer and a new browser: each is named for the bot, such as Chloe’s Computer, and changing the computer's kind keeps the name.

### Added

- Help Me Connect, when pairing cannot reach the Hub, tries each way to it, home Wi-Fi, Tailscale and the internet, shows which answer, and suggests what to try, such as joining the Hub's Wi-Fi, allowing Local Network or opening Tailscale.
- … in a conversation lists the computers, browsers and noodlets shared there, for opening again without scrolling back, as Shared does on the Mac.

### Changed

- A new computer or browser is named for its bot, such as Chloe’s Computer.
- Pairing shows the Hub it is connecting to and can be cancelled, instead of a bare Joining… spinner.
- New Session and Kick moved from … to the bot's settings, opened by tapping its name.
- Reactions sit on a message's top right corner, on your messages too, as on the Mac.
- New Bot in More shows a person with a plus instead of a bare plus.
- A web link a bot attaches shows the page's picture, title and site, like a link in a message, instead of a .webloc file.
- A noodlet from a Hub asks once before it uses the camera, microphone or devices on your local network, such as a TV, and Settings lists what each was allowed; swipe to take it back. Any noodlet reaches the internet without asking.

### Fixed

- Touching and holding any pinned bot showed the first pinned one's menu, so Unpin and Edit acted on the wrong one.
- The message field sat higher than Search in the list of bots.

## [0.12.0] - 2026-10-01

### What to Test

- Open a noodlet a bot shared: it runs on this iPhone, and responds at once to taps and typing. What it saves is still there when you open it on your Mac.
- Tap Run on Hub to watch it live from the Hub instead, then Run on iPhone to bring it back. Open it again later: it comes up where you left it.
- Touch and hold a noodlet's card and choose Open on iPhone or Open on Hub: it opens there, and next time too.
- Open a noodlet that uses the microphone or camera: it runs on this iPhone and asks for it here, and Run on Hub is not offered.
- A game with controls shows them over the noodlet; a game controller in hand plays it too.
- In a noodlet running on this iPhone, tap the keyboard button and type: a game gets the keys, and a field the noodlet selected gets the text.
- Open a game made to fill the screen: it takes the whole screen without the status bar, cannot be scrolled or zoomed by accident, and one made for landscape turns the phone sideways until you close it.
- Open a noodlet a second time: it comes up without downloading again. After the bot changes it, it downloads once more.
- Open a group: each bot's picture sits beside the last of its messages in a row, with its name above the first.

### Added

- Noodlets run on this iPhone instead of streaming from the Hub, which is faster and smoother. Run on Hub switches to watching one live from the Hub, and Noodle remembers the choice for each noodlet. Touch and hold a noodlet's card to choose before it opens. A noodlet that uses the camera, microphone or screen always runs on this iPhone. The Hub needs its latest version.
- In a group, each bot's picture shows beside its messages, as in Messages.

### Fixed

- A game's on-screen controls show over a light page too, where they were white on white.
- With the phone sideways, a game's on-screen controls keep clear of the Dynamic Island and the home bar instead of sitting under them.

## [0.11.0] - 2026-09-30

### What to Test

- Open a conversation where a bot sent a web link: a card with the page's picture and title shows under the message. Quit and reopen Noodle, or turn on Airplane Mode: the card is still there.
- A link to a page that shares no preview still gets a card with the site's name.
- With Stack chosen for files, open a message with a noodlet and several pictures: the noodlet sits whole above them, and only the pictures overlap.
- Press return in an empty message field, go back to the list and open the conversation again: the field is empty, says Message, and is as tall as the plus beside it.
- Open a computer's live view, touch and hold a window's title bar, then move: the window follows and stays where you let go.
- Pinch with two fingers to zoom into a computer or browser; move both fingers to look around, and pinch out to see it whole again. Taps land where you tap.

### Added

- Touch and hold, then move, to drag in a computer or browser live view, as with a mouse.
- Pinch to zoom into a live view, and move two fingers to look around it. The picture sharpens once you let go.

### Changed

- Link cards look as on the Mac, and are kept on this iPhone for a week, instead of being fetched again each time Noodle opens. After a week they are fetched again, and deleting a conversation removes its cards.
- Stack overlaps only files you can swipe through together, as on the Mac; noodlets, browsers, computers and voice messages sit side by side above them.

### Fixed

- A link to a page that shares no preview showed no card at all.
- A message field left with only blank lines no longer comes back taller than the plus beside it, without its placeholder.

## [0.10.0] - 2026-09-30

### Changed

- A live view that falls behind on a slow connection picks up again from a small picture built on what it already shows, instead of a full new picture that is about 40 times larger and blurry for its first moments.
- Live views start live on a slow connection: the first picture comes at a moderate rate and more follows as soon as the device confirms it can take it, instead of the first seconds arriving late.
- Brief wobbles on Wi-Fi no longer make live video lighter than the connection allows.

### Fixed

- Live views are sent at the size of their window. The window's size could go unsaid when it appeared before its connection opened, so video came larger than it needed to be.

## [0.9.0] - 2026-09-29

### What to Test

- Type a message of several lines, or press return a few times: the field grows over the conversation, and the conversation and its scroll bar stay where they are.
- Turn on Airplane Mode and send a message: it says Sending… for a while, then Not delivered in red with a red mark beside it. Turn Airplane Mode off within a few seconds instead, and it goes through by itself.
- Tap the red mark, or hold the message: Try Again sends it, Edit and Send puts it back in the field with its files, and Delete removes it. Once anything newer is in the conversation, Try Again is gone and the message is never sent by itself.
- Quit and reopen Noodle with a message that did not go through: it is still there, still marked.
- Make a new group, or open a group's info: each bot in Members shows its description under its name.
- Pull the list of conversations down until it clicks, and keep holding: the word stays in the gap above the list and does not jump over the pinned bots, also after you let go.

### Changed

- Choosing a group's bots shows each bot's description under its name.
- Live views ask for a fresh picture whenever they cannot show the next one, as after Noodle was in the background. Newer Noodle Browser, Computer and Applet send one only when asked, which keeps video from stuttering every two seconds on a slow connection.
- Live views stay live on a slow connection. They tell the Hub which pictures have arrived, so it sends less as soon as pictures start arriving late, instead of letting them pile up in the network and show a second or more behind. Update the Hub as well.

### Fixed

- Adding lines to a message no longer moves the conversation or its scroll bar.
- Pulling to refresh past the click no longer makes the word jump and draw over the pinned bots and the first conversations.
- A message that does not go through is tried again by itself while it is still the newest, and otherwise stays marked Not delivered, with Try Again, Edit and Send, and Delete, instead of an error under the conversation that stayed until the next message.

## [0.8.0] - 2026-09-29

### What to Test

- Ask a bot to make a simple game with arrow keys and a jump button, then open the game from its message: a d-pad and buttons show over it instead of the keyboard, and holding one keeps moving. Needs Noodle Applet, the Mac or Hub on the next update.
- The controller button at the top hides and shows the controls; the keyboard button beside it still types into the game.
- Pull the bots list down slowly: the Noodle word writes itself as you pull, is whole when letting go refreshes, and goes once the list has refreshed.
- React to a message: the reaction sits over the bubble's top corner, as in Messages, and tapping it takes yours back. On a reply with a file, it marks the text, which now comes before the file, as on the Mac.
- Connect a game controller: it plays the game, and once you press something on it, only the buttons it has no room for stay on the screen.

### Added

- Games your bots make show a controller over the live view instead of the keyboard, and game controllers play them too.

### Changed

- Pulling a list to refresh writes the Noodle word instead of showing a spinner.

### Fixed

- Reactions sit over the message's corner, as in Messages, instead of on their own line under it, and mark the text rather than a file sent with it. Reacting no longer moves the conversation.
- A message's text shows before its files, as on the Mac.
- Reaching a Noodle Hub no longer sometimes waits 10 seconds and fails with "The Hub did not answer in time" when a Hub has recently started or stopped on the same Mac.

## [0.7.0] - 2026-09-29

### What to Test

- Pin a bot, then ask it to set its status with Messenger (for example, "set your status to Reviewing PR 42"): the status shows in a bubble over its circle. Needs the Mac or Hub on the next update.
- While a pinned bot has a reply you have not read, its bubble shows the start of that reply in bold instead. Open the conversation and the bubble goes back to the status, or away.

### Added

- Pinned bots show a bubble over their circle with the start of an unread reply, or else the status the bot set.

## [0.6.0] - 2026-09-29

### What to Test

- Pull down on the bots list and type in Search: only bots whose name, description or conversation match are listed, in one list without the pinned circles. Accents and capitals do not matter.
- Touch and hold a bot in the list: a menu offers Pin and Edit Bot…. On a pinned circle it offers Unpin and Edit Bot….
- In a conversation, tap the … button at the top right: New Session asks first, then starts the bot with a fresh context. When the bot has failed, Kick is there too and starts it again, asking first when the Mac or Hub would. Try it with a bot on your Mac and one on a Noodle Hub.
- With a phone paired to a Mac, create or edit a bot: Harness lists the harnesses installed on the Mac and their profiles, by name, and Model lists all of the chosen harness's models. Needs the Mac on the next Noodle update.
- Create or edit a bot and choose a model with reasoning efforts, such as a Codex model: Effort appears under Model and offers Default and the model's efforts. Switching to a model without the chosen effort resets it. Needs the Mac or Hub on the next update.
- Paired with a Mac serving your devices (Settings > Hub in Noodle): create a computer and a browser, add a tool and sign it in, then give them to a bot. They appear in Noodle on the Mac too, and the bot can use them.
- Paired with a Mac serving your devices, edit a bot and change its model or effort: the bot restarts, and its next reply comes from the new model. Needs the Mac on the next Noodle update.
- Create or edit a bot and open Harness: a harness lent under a profile shows its name with the profile on a second line; check that a long profile, such as an email address, reads cleanly. Once chosen, it reads on one line, such as Codex · you@example.com.
- Open a conversation: the Message field and the + beside it are as tall as Search on the bots list.
- Close a game noodlet's window on the Mac, such as a canvas game, then watch it from the phone: it plays and moves, rather than showing only its background. Needs the Mac on the next Noodle Applet update.
- With no Browser window open on the Mac, watch a browser tab from the phone that plays a video or animation: it keeps moving. Open another tab from the phone and it moves too. Needs the Mac on the next Noodle Browser update.
- Send a message with a web link: in your blue bubble the link reads in white and underlined.
- Tap a web link in a conversation: it opens in a preview inside the app, whose Safari button continues in Safari. Turn off Preview Web Links in Settings, from the … button on the bots list, and it opens in Safari straight away.
- In Settings, from the … button on the bots list, choose Wrap, Vertical or Stack for Attachments, then open a message with several pictures: they sit side by side, one below another, or overlapping.
- Stop Noodle on the Mac or Hub your phone is paired with, then pull down on the bots list: its bots' dots turn grey, and in Profiles, from the … button, the Hub reads Not connected. Start it again and pull down: the dots show each bot's state again.
- Tap … on the bots list, then New Group: name it, pick some bots and tap Create. The group appears in the list and on the Mac. Send a message: its bots answer, each named above its replies.
- Make a group in Noodle on the Mac or Hub: it appears on the phone. Touch and hold it and choose Edit Group…, or tap its name in the conversation, to rename it, change its bots, set its background or delete it.

### Added

- Search the bots list by name, description or what was said, as on the Mac.
- Touching and holding a bot shows a menu with Pin or Unpin and Edit Bot….
- Kick and New Session, in a conversation's … menu, start a stuck bot again or give it a fresh context, as on the Mac.
- New Tool lists the services your Hub offers, with search, and adds the one you tap and signs it in. Your own MCP server is under Custom MCP Server at the end of the list.
- Effort, in the bot editor, sets how hard the bot's model reasons, when the model offers a choice.
- Web links open in a preview first, as on the Mac, with a button to continue in Safari. Preview Web Links, in Settings, turns this off.
- Settings, in the … menu of the bots list, holds options for the whole app.
- Attachments, in Settings, lays out a message's files side by side, one below another or overlapping, as on the Mac.
- Groups: see, create, edit and delete conversations with several of your bots, as on the Mac.

### Changed

- Harness lists a profile under its harness's name, and shows the chosen one on a single line.
- Profiles shows whether each Hub is connected, and the bots of a Hub that is not show as offline instead of their last known state.

### Fixed

- The Message field in a conversation is as tall as Search on the bots list.
- A link in your own message is no longer lost against the blue of its bubble.
- Noodle Hub is tried again for a few seconds when it is starting up or the network is settling, instead of failing at once.
- A bot's harness shows its name rather than its internal identifier when the Hub no longer lends it under the same profile.
- Switching a new computer between Shell and Desktop changes its name to match, unless you typed your own.
- On a Mac serving your devices, creating or changing tools, computers and browsers no longer fails with "Manage tools, computers and browsers in Noodle on the Mac." The phone works on the Mac's own ones.

## [0.5.0] - 2026-09-28

### What to Test

- Open a conversation: its latest message sits just above the message field, with no gap under it, and the conversation does not sit shifted to the side before you first scroll.
- The app icon on the Home Screen is Apple's system blue, matching the Mac apps.
- Swipe right on a bot and tap Pin: it moves to a circle above the list, as in Messages. Tap the circle to open the chat; touch and hold it to unpin.
- Touch and hold a message: as in Messages, the conversation blurs, the message lifts, reactions float above it and Copy below. Tap a reaction to add or take it back, or tap outside to close. Try messages near the top and bottom of the screen, and a long one.

### Changed

- The app icon uses Apple's system blue, the same flat blue as the Noodle Mac apps.
- Touching and holding a message lifts it with reactions above and actions below, as in Messages.

### Fixed

- A conversation no longer opens scrolled past its end and slightly to the side.

## [0.4.0] - 2026-09-28

### What to Test

- Open an invitation link on the phone: it asks Join this Hub? with the Hub's key before joining. Compare the key with the one under the invitation on the Hub; Cancel joins nothing.
- In a Hub's profile, Hub Key matches the key under its invitations.
- Create or edit a bot: after choosing a harness, choose its model. With a plan that limits models, only those are offered.
- In your profile, tap Pair Another Device: scan its QR code with another phone or iPad, or copy or share the link. Once it expires, tap New Invitation.
- On the Hub, in Settings > Users, turn off Can Pair for your user: Pair Another Device no longer shows after you pull to refresh your profile.
- In Tools, sign a connection in: its sign-in page still opens and the connection signs in.

### Added

- Choosing a bot's model from those your plan on the Hub allows.
- Pair Another Device, in your profile, shows an invitation for another of your devices to join your Hub, when the Hub allows it.

### Security

- A Noodle Hub can no longer show a sign-in page on its own. The app shows one only for a sign-in you started, and only if it is a web page.
- An invitation link opened on the phone, from a web page, message or the Camera app, asks before joining and shows the Hub's key. Scanning or pasting an invitation in Noodle still joins straight away.
- A Hub's profile and Pair Another Device show the Hub's key.

## [0.3.2] - 2026-09-27

### What to Test

- Tap a notification of a new reply: the app opens that conversation.

### Fixed

- Tapping a notification no longer closes the app.

## [0.3.1] - 2026-09-27

### What to Test

- Leave the app and have a bot reply: a notification arrives with the bot's name and its reply.

### Fixed

- Setting up notifications waits until the phone is registered for push, which CloudKit needs before it notifies it; before, CloudKit refused them.

## [0.3.0] - 2026-09-27

### What to Test

- Record a voice message and tap the cross to discard it, including just beside it.
- Open a shared browser, computer or noodlet and rotate the phone both ways: it stays open.
- Open a picture in a message with several files and swipe to the others.
- Read a conversation on your Mac: its unread dot on the phone goes away. Read one on the phone: it clears on your Mac.
- Pair a second phone or iPad: conversations you already read elsewhere are not unread there.
- Allow notifications, then leave the app and have a bot reply: a notification arrives with the bot's name and its reply, and tapping it opens the conversation. Several replies in a row leave one notification.
- With the app open, no notification arrives. Reading the conversation removes its notification.

### Added

- Notifications of new replies while the app is closed or in the background, with the bot's name and what it said. This needs a Hub from this release on.

### Changed

- Opening a picture or file from a message lets you swipe through the message's other files.
- Conversations you read on another device are read here too, and reading here clears them on your other devices. This needs a Hub from this release on.

### Fixed

- Tapping beside the discard button while recording no longer opens the picture or message behind it.
- The live bars scroll smoothly while recording instead of stuttering.
- Rotating the phone no longer closes a shared browser, computer or noodlet you are watching.

## [0.2.2] - 2026-09-27

### What to Test

- Tap the plus by the message field and send a photo, a file or a camera shot from the panel.
- Record and send a voice message.
- Open a conversation with many pictures: it should not jump while they load.
- Send a message, and scroll up while a bot replies: you stay where you are.

### Changed

- The message field is taller, as in Messages, and holds the microphone and send button. The plus opens a panel with Camera, Photos and Files that grows out of it.

### Fixed

- A conversation no longer jumps while pictures load: each keeps the room it needs from the start, on Hubs that send the picture's size.
- Sending a message scrolls the conversation down to it. At the bottom, a new reply scrolls into view from its first line; scrolled up to read, you stay where you are.
- Recording a voice message no longer closes the app.

## [0.2.1] - 2026-09-26

### What to Test

- Join a Hub whose bots have photo pictures: chats show at once and the pictures follow.
- Rename a bot that has a picture; the picture stays.
- Open the app to see the swirl write Noodle before Pair.

### Changed

- Noodle opens with a swirl that rises from the bottom of the screen and writes its name, then shows Pair.

### Fixed

- Connect to a Hub whose bot list or live views are large, such as bots with photo pictures, instead of stopping at “The message is too large.” Chats show at once and bot pictures follow, each fetched once and kept; editing a bot no longer sends its picture back.

## [0.2.0] - 2026-09-26

### What to Test

- You need an invitation to a Noodle Hub. Join it by scanning its QR code, pasting its link or opening the link on the phone.
- Chat with your bots: send messages, photos, files and voice messages, and react to replies.
- Make a bot with New Bot, then change its picture, background, tools, computers and browsers in its settings.
- Tap a browser, computer or noodlet a bot shares to use it live.
- Join a second Hub from Profiles and switch between them, or show them all together.

### Added

- Open a browser tab, computer or noodlet a bot shared: tap its card to see it live on the Hub's Mac, tap to click, drag to scroll, and type with the keyboard button. Turn the phone sideways to give it the whole screen. Its bot waits while you have it open. Cards show the latest picture of a noodlet and the latest lines of a computer's terminal.
- Give a bot tools, computers and browsers from its settings. Tools, Computers and Browsers list yours on the Hub; tap one to let the bot use it or not, + adds one, and swiping deletes it. A tool that needs signing in opens its sign-in page on the phone.
- Join your Noodle Hub from an invitation: scan its QR code, paste its link, choose a photo of the QR code, or open the link. Noodle then shows who you joined as, your plan and whether the Hub is connected, and can leave the Hub.
- Chat with your bots on the Hub. They are listed like Messages, newest conversation first; tap one to read the conversation and send messages, and replies appear as the bot writes them. The app opens on what it last saw, including the harnesses your plan lends, and catches up with the Hub in the background.
- Make bots on the Hub with New Bot in the … menu, choosing a name, a colour and one of the harnesses your plan lends. Tap a bot's picture at the top of its chat to edit or delete it. Profiles in the same menu lists every Hub you joined: tap one to show its bots, open its details to see who you joined as or leave it, or add another Hub with Add Hub. With Show All Hubs Together, the bots of every Hub share one list, each marked with its Hub, and New Bot asks which Hub to make it on.
- Send photos, videos, camera shots and files with the + button next to the message field. Pictures show in the conversation, other files as cards that open in Quick Look, and web links show a preview. Your latest message says whether it was sent and delivered.
- See which bots replied since you last opened their conversation: a blue dot marks them in the list.
- Long replies fold after eight lines with Read more. Unsent text stays in each conversation, and a copied image can be pasted into the message field.
- React to a message by touching and holding it, with the same twelve reactions as on the Mac. Reactions show under the message with a count, and tapping one adds or takes back yours. A dot on each bot's picture shows whether it is working, ready or failed, as on the Mac.
- Send voice messages with the microphone next to the message field. Speech is transcribed on the device as you talk, and the bot gets the transcript with the audio. Voice messages play in the conversation with their waveform; touch and hold one to read its transcript.
- Type @ and part of a bot's name to pick it from a strip above the message field, as on the Mac.
- Give each conversation a background in the bot's settings: one of the Mac's four presets, a photo, or an image made with Image Playground. Touch and hold a picture in a conversation to use it as the background. Backgrounds stay on this phone.
- Edit a bot's picture as on the Mac: a photo or Image Playground image, or one of the Mac's symbols on a colour.
- Pin bots to the top of the list by swiping right. Pins stay on this phone.

### Fixed

- The join sheet no longer repeats its heading.
- The unread dot in the list of bots sits evenly between the screen edge and the bot's picture instead of against it.

### Changed

- Conversations open on their newest messages and load earlier ones as you scroll back; card pictures fill in as they come into view.

## [0.1.0] - 2026-09-25

### Added

- Try an early placeholder of Noodle for iPhone and iPad. It shows the Noodle symbol and does nothing else yet.
