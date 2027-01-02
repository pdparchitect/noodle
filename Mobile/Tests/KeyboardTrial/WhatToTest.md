# What to Test

This internal build replaces the normal Noodle app. Before installing, note the version you have, confirm it is available under Previous Builds in TestFlight and check which Hubs and chats you see.

1. In Noodle settings, open Dictation Trial and check microphone and speech permissions. Add Noodle Dictation under iPhone Settings → General → Keyboard → Keyboards. Allow Full Access to test Speak.
2. Try Speak, Stop listening and Insert in Notes and Messages. The current app should stay in front. Switch keyboards while speaking and check that the microphone stops.
3. Compare the iPhone microphone key, if shown, and Use This Text. The latter previews only what iOS makes available. Nothing goes to a bot.
4. In Noodle settings, open Chat Trial. It shows 5,000 made-up messages and sends nothing. Scroll, type a message and send it, and try Record and Send voice. Under Actions, try Whole reply and Stream reply, then scroll up while a reply grows. Look for an empty space under the last message, a blank screen or a jump. The two lines at the top show the measurements. A screenshot of them helps.
5. In Noodle settings, Chat Video has four ways to play a chat's video background. Play a video from another app in Picture in Picture, choose a way, then close and reopen a chat with a video background. Note for each way whether the other video plays on and whether the background still moves. Repeat with music in headphones.
6. To return, open TestFlight → Noodle → Previous Builds and install the normal version you noted. Keep Noodle installed throughout. Check that the same Hubs and chats are present without pairing again. Report the iOS and build versions if anything changed.
