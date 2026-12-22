# Changelog

All notable changes to this project are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[semantic versioning](https://semver.org).

## [Unreleased]

### Added

- **A dictaphone as the app icon, and Settings › General › App Icon to make it yours.** The icon is a black dictaphone with a
  silver speaker grille and a red record button, standing on warm stone, light or dark with the system and tinted or
  clear as the system shows icons. On the Mac, the settings let you choose the body, the speaker grille, the
  record button and the background, from swatches or any colour, or start from a preset (silver, titanium, white,
  midnight); the Dock shows your dictaphone while the app runs, in light or dark with your Mac. On iPhone and iPad
  the presets are icons of their own for the Home Screen. It replaces the speech bubble and the light, dark and indigo
  icons.

- **iPhone and iPad.** The same app for the meetings around a table: put the phone in the middle, tap *Record* and lock
  the screen. It records the room through the built-in microphone, with a live transcript, tells the voices apart
  afterwards and names the ones it knows, all on the device. On the iPhone, *Record* sits above the tab bar on every
  screen and turns into the running recording's time, level, pause and stop; the recording screen has the transcript
  and the buttons to mark, pause and stop. Today, People with the voice map, and Search; a planned
  meeting offers to record it. The iPad has a sidebar, the list with the meeting beside it, and the Mac's keyboard
  shortcuts. *Who is this?*, the summary, the speakers and the settings are the Mac's own views laid out for
  a narrow screen. A phone call interrupts a recording, which carries on afterwards, and on iOS 26
  a meeting goes on being processed with the screen locked.
- **iCloud sync.** Settings › General › iCloud keeps meetings, people and the voices the app learned the same on your
  Mac, iPhone and iPad: record on the phone, read on the Mac, and a voice named on one device is known on the others.
  The recordings come along too (*Include recordings*, on by default; about 20 to 60 MB of iCloud storage per hour). It
  uses the private database of your iCloud account through CloudKit, works offline and catches up later, sends a
  meeting once it is finished, and when two devices changed the same thing the later change wins. Someone met on two
  devices before the sync becomes one person. Off until you turn it on; the iPhone offers it when it starts the first
  time. *Delete from iCloud* removes everything there and leaves the devices' data alone. Needs a build signed with a
  team that has iCloud (`TR_ICLOUD = YES` in `Config/Local.xcconfig`).
- **The recording on the Lock Screen and in the Dynamic Island.** On iPhone and iPad a running recording shows as a
  Live Activity: its title, a clock that keeps running, the markers, and buttons to pause, mark a moment and stop,
  without opening the app. *Record a Meeting* starts a recording from Control Center, the Lock Screen, the Action
  Button, Siri or Shortcuts.
- **Only your meetings.** Calendar events with guests that you're neither among nor organizing (a team's shared
  calendar, a colleague's) no longer show up on the start page or remind you. *Not my meeting* in an event's popover,
  its context menu or the reminder hides a series or everything from its calendar; Settings › General lists what's
  hidden and brings it back. A meeting that is in two calendars shows once.
- **A website** at [lukaskaibel.github.io/transcripts-app](https://lukaskaibel.github.io/transcripts-app/): the app
  on one screen, with a note that it is coming to the Mac App Store, and the pages a store listing needs: privacy
  policy, terms of use, support with common questions, and the Impressum.
- **Continue recording a meeting you stopped.** *Continue Recording* (⇧⌘R, in the meeting's toolbar, its menus and
  the banner while it is processed; in the menu bar for half an hour after it ended) records on where the meeting
  stopped: the live transcript goes on from the old one, and afterwards the whole meeting is transcribed again as one,
  with the names you gave kept. A processing pass that was under way stops.
- **Merge a meeting that was recorded in parts.** *Merge…* in a meeting's menus lists the meetings of that day it can
  be merged with, those recorded right before and after it already ticked. Their recordings go one after another into
  the first, with a two-second pause between them, and the meeting is transcribed again as one: the names you gave in
  each part, the markers and the action items stay, and the other meetings are deleted. Imported recordings can be
  merged too, with each other and with what the Mac recorded (a call's video a meeting app saved, say): all voices are
  on one track in such a file, so the merged meeting becomes one track as well, with your microphone and the call mixed,
  and is transcribed like an imported file.
- **Copy the whole transcript.** *Copy* above a meeting's transcript (also ⌥⌘C and *Copy Transcript* in the meeting's
  menus) puts the transcript on the clipboard as Markdown, one paragraph per speaker turn with the name and the time.
- **A recording ends with the meeting.** On the Mac the app watches the call app that held the microphone during the
  recording (Zoom, Teams, Webex, Meet in Zen, Firefox, Chrome, Safari, Arc, …): once it has neither used the microphone
  nor played sound for half a minute, the call is over, however long it ran past the calendar, and the recording stops
  and is cut back to the moment the call ended. Being muted doesn't count, since the call still plays, and neither does
  a waiting room before the call has begun. What you say in the room after hanging up isn't recorded into the meeting. A
  meeting without a call, on the Mac or the iPhone, ends after ten minutes in which nobody said a word, cut back to the
  last words. A notification says why the recording ended and offers *Continue Recording*; the same message waits in the
  app's window until you close it, should a Focus hold the notification back. Settings › Recording › *End the recording
  when the meeting is over*, on by default.

### Changed

- **The quiet look everywhere.** The places the new design had not reached yet follow it now. A person has a page like a
  meeting: the circle, the name, one sentence about their voice, their meetings; *How They Sound* opens the voice as a
  picture with one question at a time instead of bars, warnings and sample lists. *Who's Speaking?* is a small panel with
  a line, a play button and *Yes* or *No*. The people page is a list of people with one card for the voices without a
  name. Search is a field and a list. The panel of a planned meeting is its time, title, guests and one large button. The
  menus of meetings and people are a third shorter, and the ones on iPhone and iPad are the same. Settings are four pages
  instead of eight (General, Meetings, Recognition, Summary), each option with one line of explanation or none.
- **The menu bar is quieter while you record.** A small red dot and the time, instead of a large record symbol. Its
  menu shows only the recording, with the same controls as the bar at the bottom of the window: the time, the sound,
  pause, marker and stop. A click on the meeting's title opens the live transcript. The last words, the last meetings
  and the way to the settings are gone from it until the recording ends.
- **A meeting is finished seconds after it ends.** The careful pass over the recording now runs along while you are
  still recording, so only a short rest is left: 5 seconds instead of 43 after an hour on an M4 Pro. The transcript and
  the voices are the same as when the pass starts at the end; what was worked out ahead is only used where the sound
  underneath is still the same. After *Continue Recording*, a recording cut back to the end of the call or a crash, the
  app works out again whatever is missing. The live transcript comes first, and a device that gets too warm leaves the
  work for the end.
- **The call's echo comes out five minutes at a time**, each judged by the twenty minutes before, so a change of the
  volume or the place in the middle of a long meeting counts only from there on.
- **The voice map is a picture instead of a chart.** It stands at the top of People all the time, without a frame, a
  legend or a switch: each dot is something a person said, in their own colour, where it lies among the others, and their
  circle stands in the middle, larger the more the app has heard of them. A dot is deeper in colour the more it sounds
  like that person usually does. Where two people sound alike, their dots mingle, side by side and none over another. The circles spring up one after another when the page opens. The pointer on someone, there or in the list,
  brings them forward with their name while the others step back. A click goes closer: all their dots in a soft glow of
  their colour, and beside them
  how many meetings and how long they have spoken, whom they sound like, their voice to listen to, and the way to
  everything else. A dashed circle asks who it is.
  The dots in a person's own window have lost their frame too and wear the same colour.
- **One list instead of a sidebar.** The window opens on *Today*: the meeting that runs or starts within ten minutes in
  a box of its own, with when it starts, who is invited and the buttons to join and to record it, then today's other
  meetings and recordings, and below them everything before, by week and month. Each meeting shows everyone who spoke as
  a circle in front of its name, in a colour of their own and as large as their part of the conversation; the same
  circles stand large beside the title on the meeting's page, where a click lists everyone. The line under the title has the date and,
  when there are any, the voices without a name. Sidebar, inbox and inspector are gone: a meeting is one page with its
  summary and its transcript below each other, and the line under its title says when it was and with whom. On the
  Mac the title bar switches between *Today* and *People* (⌘1, ⌘2) and holds the search and the settings, and at the
  bottom, in clear glass, are the record button and a separate one that imports. On the iPhone the tabs and the record button are at the
  bottom, import and settings at the top right.
- **The transcript is easier to read.** Who speaks stands small above their words, with their circle and in their colour,
  so a name no longer looks like a sentence; the words have more room, and someone who goes on after a pause isn't
  named again.
- **A meeting slides in from the side.** The list moves away under it and comes back the same way, as on the iPhone; with
  *Reduce Motion* it fades.
- **After a recording the meeting says what is happening to it.** One large ring with the percentage and the steps below
  it: take the echo out of the microphone, write everything down and tell the voices apart, recognise the voices you
  know, write the summary. At the end the ring fills to 100 %, says *Done* for three seconds and makes way for the
  meeting. It replaces the bar with the quick live transcript below it, which would have changed under
  your eyes; in the list the meeting's ring fills too.
- **The sound while recording moves evenly.** The bars glide past instead of jumping on ten times a second, in the bar, the
  live transcript and the menu bar, and cost less power.
- **The recording plays at the bottom, like the song in Music.** A glass bar over every page shows the time, the sound,
  pause and stop. A click slides the live transcript up over the window (a sheet on iPhone and iPad); the × at the top
  left, Esc or ⌘L closes it, and the recording runs on. It replaces the live window.
- **The live transcript reads like lyrics.** Large words that fade in one after another as they are spoken, the newest
  at the bottom, older lines fading out above. *So Far* shows the live summary, the tasks heard and your own notes.
- **Naming a voice is one question.** Click "2 voices without a name" under a meeting's title: the sample plays, the app
  says whom it thinks it is and why, and *Yes* or *Someone Else* settles it. A click on a name there lists everyone who
  spoke, to change any of them. A click on a name in the transcript opens the same kind of panel, *Who says this?*: the
  passage to listen to and the people of the meeting to give it to, or the whole voice. A click on a passage's time
  plays it from there; the button that came up under the pointer is gone.
- **Far fewer voices to name.** A few seconds of speech that the voice separation made a speaker of their own now join
  the person in the meeting they clearly sound like, line by line, instead of waiting for a name. What counts is how far
  that person is ahead of everyone else, since a short answer never sounds as much like someone as a long turn does. The
  lines count as recognised, not confirmed, and can be sent back behind the ⓘ, which stays grey for them. The app no
  longer asks about voices under ten seconds or two people talking at once, unless somebody called the voice by name;
  they can still be named in the transcript.
- **The calendar's guests are the people you know.** A guest listed by address (anna.berger@example.com) is now
  recognised as Anna, so an invitation helps to tell who speaks. A new guest is offered by name instead of by address,
  once, and you are no longer offered as your own guest.
- **The menu bar is the recorder; the floating recorder is gone.** While you record, the menu bar shows the time and a
  red dot, or a warning sign when no sound comes from the microphone or the call. Its menu shows the meeting, a large
  timer, the sound coming in and the last words heard, with big buttons to pause, stop and set a marker, and *Fix…*
  next to a problem with the sound. Without a recording it starts one with one big button, under the meeting that is
  about to begin. The last meetings show whether they are summarized or still being processed. Settings › Recording no
  longer has *Show Floating Bar*.
- **Lines the app isn't sure about read like lyrics.** The ⓘ next to a person in the list of voices opens *Who's Speaking?*:
  every line in question, bold and in colour among the grey lines said around it, one tab for each group of lines that
  sounds like someone else and one for the lines the app moved. Played, the lines come one after another, each cut to
  where the voice is and from its own side of the call only, so a line of "Um," that ran on for 13 seconds of you
  talking is now just the "Um,"; the line you hear lights up and stays in view. Who said them is one click on a name
  below, the person they sound like first, instead of a menu behind three dots; a right-click answers for one line.
- **A Mac app like Apple's own.** The main window is built like Notebook and the Mac's own apps: the system's sidebar,
  glass buttons in the toolbar with search, and the inspector on the right (⌃⌘I). A meeting reads like a note:
  a large title, the summary with headings and its action items as a checklist, and *Summary* and *Transcript* in the
  toolbar to switch between them. The inspector lists the meeting's details and its people as Contacts would, with how
  long each one spoke, instead of bars and percentages. Buttons are capsules, the command palette floats like
  Spotlight, playback is a bar floating over the page, and the menu bar's menu looks like the system's menus.
- **Nobody is named while you record.** The live window has a large timer, the sound of the last seconds, the transcript in paragraphs (only your
  own lines are marked) and pause, stop and a marker floating at the bottom. Who is talking is settled after the
  meeting, from the whole recording, where it is right far more often. On the iPhone the recording screen has the time,
  the sound and the buttons at the bottom, as in Voice Memos.
- **Naming a voice is one question.** A quiet bar above the summary says how many voices have no name.
  *Name Voices…* asks about them one at a time, the way Photos asks about a face: the voice plays and the app says
  whom it thinks it is, *Is this Jonas Weber?*, answered with *Yes* (Return) or *Someone Else* (the other guesses,
  the invitees, everyone known, a new name, you, or nobody in particular). The suggestion cards, the name chips in the
  transcript and the numbered list are gone. A click on a speaker's name in the transcript names the voice, or with
  *Only This Passage* gives just those lines to someone else; lines the app moved and a speaker who sounds like two
  voices wait behind the ⓘ next to the person in the list of voices.

- **Summaries go into detail.** Below the overview, decisions, action items and open questions, the summary now goes
  through every topic of the meeting with what was reported, the arguments, who does what and where it landed. Each part has a button that copies it (on the Mac when the pointer is over it), the action items copy as a
  checklist with owner and due day, a single task from its row, and the whole summary as Markdown with ⇧⌘C or from a
  meeting's menu. A task you checked off stays checked off when the summary is written again. Summaries written
  before have no topics until you write them again.

- The app asks for the microphone in words that fit the Mac, the iPhone and the iPad alike.

### Removed

- **The list of everyone's open action items.** It only ever grew. Action items stay where they were agreed, in the
  summary of their meeting, to check off and to copy.

### Fixed

- **Through speakers, the live transcript shows the call once.** What came out of the speakers and back into the
  microphone stood there a second time, as *You*: the echo was only taken out after the meeting. It now comes out while
  recording as well, learned from the last minute of the call and up to date within seconds; for the first ten seconds,
  before the echo is known, lines that repeat the call are left out by their words. The recording itself and the pass
  after the meeting are unchanged. `transcripts-cli echo` writes the microphone without the echo, `transcripts-cli
  record --live-only` shows how long the call stood there twice.
- **The project builds again from a fresh checkout.** `.gitignore` meant fastlane's `vendor/` and, on a Mac, left out
  three new files under `Packages/Vendor` too.
- **On the iPhone, the name of a speaker in the transcript opens its menu.** The text below it took the tap.
- **The microphone records while a browser call uses it too.** When Meet in Zen (or another app with Apple's voice
  processing) took the MacBook's microphone, macOS handed Transcripts the microphone's three raw channels without a
  speaker layout; mixing them down failed, so the recording got exact silence and the menu bar showed *Fix…* although
  the microphone was allowed. The channels are now mixed by the app itself and made as loud as the processed
  microphone (the raw channels are about 20 dB quieter), and a microphone that delivers only silence is started again,
  less often each time. *Fix…* opens Sound › Input when access is allowed, not Privacy, and the message says what to
  check there. `transcripts-cli mic` shows per second what the microphone delivers.
- **A video with a few damaged seconds of sound is transcribed.** Videos a meeting app saved can have a stretch of
  sound that macOS won't decode (other players skip it), and importing one ended in *Processing failed*. The damaged
  stretch is now silence of its length, so everything after it stays at its time; only a file of which more than a
  tenth is damaged still fails.
- **An imported recording starts when it was recorded.** A file written all at once when the recording ended, as
  meeting apps save their videos, showed the end as its start, 35 minutes late for a 35-minute call. Its start is now
  its length before that; a voice memo, written while it was recorded, keeps the time it was created.
- **Naming a voice asks about the right person, with what the voice really says.** The summary's language model
  could name an unknown voice after someone who already spoke in the meeting, with one of that person's own lines as
  "proof"; the name it gives now has to be in the sentence it quotes, and such names in meetings from before are
  judged by the voice again. Someone who already has a voice of their own in a meeting is no longer the app's guess
  for another voice there that only sounds a little like them. And *Name Voices* shows the line its sample plays, not
  the voice's longest lines from elsewhere in the meeting.
- **Short answers no longer sound like a voice of their own.** The speech recognition stretches the last word before
  a pause over the silence after it, so an "Um," could last 13 seconds, and the app took the line's voice over all of
  that. Answers made mostly of silence then sounded alike and like nobody, and a person seemed to have two or three
  voices. A line now ends where its speech ends, and its voice comes from that speech only; the highlight while
  playing follows the words, and talk time is what was said. Meetings from before are fitted once from their
  recordings, without transcribing them again; names you confirmed stay as they are.
- **Each person is in a meeting once.** The voice separation now and then splits one person into two voices, and
  naming both, the app recognising one of them, or merging two people left that person twice among the meeting's
  people. Their voices now become one, in meetings from before too; your lines that came through the call join your
  microphone's. What the app only recognised waits behind the ⓘ as lines the app moved, to keep or send back.
- **Recording on iPhone and iPad runs smoother.** The waveform and the level no longer wait for the speech
  recognition when it falls behind; the bar above the tab bar and the recording screen no longer redraw with every
  level change; the phone transcribes the live preview less often and no longer measures a voice per line it doesn't
  need. The live transcript stays where you scrolled to read, with a button back to the newest words, and opens at
  the newest words.
- **The people you know stay in a room's live transcript.** On iPhone and iPad, and on a Mac without a call, lines of
  people the app knows were taken for the call coming back through the speakers and left out.
- **A room recording isn't all yours while it is processed.** Its lines no longer show your name until the voices are
  told apart; the meeting being recorded opens the recording screen; *Voices without a name* no longer pops up over the
  meeting whose banner already says so; on a phone, the summary's buttons move under the text instead of squeezing it;
  English says *Ready · all on device* on iPhone and iPad too.
- **No false *No audio from the call* while everyone waits for the meeting to begin.** Once the call's sound came
  through in a recording, the warning stays away for the rest of it; and where it came through before, a silent start
  gets a minute and a half instead of 20 seconds.

## [0.1.0] - 2026-10-07

The first version: everything below is new.

### Recording

- **The call and you, separately.** Your microphone and everything the Mac plays (Zoom, Teams, Meet in the browser,
  …) are recorded as two tracks with a Core Audio process tap, without a virtual audio driver, so the app knows for
  certain which lines are yours. The tap is read at the output device's real sample rate and follows it when it
  changes.
- **Speakers instead of headphones work.** After a meeting the call's echo is taken out of your microphone track,
  predicted from the call track itself (delay, room and level per frequency band). Playback has every voice once,
  and your own lines stay complete.
- **A menu bar item and a small floating recorder** you can move anywhere; the live window when you want to read
  along. Pause, markers with a note, and a warning when the microphone or the call stays silent.
- **Knows your calendar.** Meetings are named after the event and know who was invited. A notification with a
  *Record* button when a meeting starts; calls without an event are noticed too, and you're reminded to stop when
  the call ends.
- **Import** of audio and video files: voice memos, Zoom recordings, a meeting recorded in a room.

### Transcripts

- **Transcribed on the Mac.** NVIDIA's Parakeet model runs on the Neural Engine through FluidAudio: a live
  transcript while you talk, and a second, careful pass when the meeting ends. 25 European languages, also mixed.
- **An archive you can search.** Meetings grouped by day, full-text search across every transcript (⌘K), playback
  from any line, and Markdown export.

### Voices and names

- **Learns who is speaking.** Every line of a transcript gets its own voice fingerprint, and a person is all the
  lines assigned to them, grouped by how they sound: their voice (or voices, with another microphone), and strays
  that don't count. A clear match is named automatically, a weaker one is suggested, and an unsure one reads
  "Hai or Julian?", also in the summary.
- **Corrections carry through.** Only what you confirm defines a voice. After every confirmation or correction, every
  voice you haven't settled is judged again, so an early mistake doesn't steer later meetings. Lines that sound
  clearly like someone else move there, marked, with *Keep* and *Move Back*.
- **"Who is this?"** after a meeting: one voice after another, the sample playing, its likely names first; a number
  key or Return names it.
- **Names from the conversation.** Introductions ("I'm Paula"), thanks ("thanks, Jonas"), answers and handovers by
  name, and the calendar's invitees become suggestions, in all ten interface languages, including names that change
  when someone is called by them (Polish "Anno" for Anna).
- **The voice map** at the top of the People screen: every line as a dot, lines that sound alike close together, so
  you see which voices the app could mix up, whose voice falls into two groups and which lines fit nobody.

### Summaries

- Overview, decisions, tasks with owner and due day, and open questions, from Anthropic, OpenAI, Google or a local
  model in Ollama, automatically after each meeting or on request, plus an optional live summary while recording.
  Written in the meeting's language or one you choose. API keys stay in the Keychain.

### Everything else

- **Ten interface languages:** English, German, French, Spanish, Italian, Portuguese, Dutch, Polish, Russian and
  Ukrainian: the languages the speech recognition transcribes best. The app follows macOS, or the language picked in
  Settings.
- Four app icons in Apple's style: automatic (light, dark, tinted or clear with the system), light, dark and indigo.
- A demo mode with made-up meetings (`-demo YES`), in German or English.

[Unreleased]: https://github.com/lukaskaibel/transcripts-app/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/lukaskaibel/transcripts-app/releases/tag/v0.1.0
