# Backlight: everything it does

The short version, with screenshots, is the [README](README.md). This is the long one.

A small, quiet web browser for macOS 27, written in Swift on the WebKit that
ships with the Mac. No dependencies, no telemetry, nothing sent anywhere but
the pages you open (and what "Network traffic" below lists: a once-a-day look
for newer versions, which Settings turns off, and a page's text when you have it
translated by Google; and, after a crash, an anonymous report
only if you say yes to the question that shows all of it first, or turn on
Settings › General › Send crash reports without asking).

Website: https://mbahakeskin.github.io/Backlight/ (built from `site/`, served from `docs/`: run `python3 site/build.py`, commit, push).

- The page takes the whole window. Tabs live in a sidebar that comes out when
  the pointer reaches the left edge; back, forward, reload and the address
  come down from the top edge. Either can be pinned open (View menu). Or,
  in Settings › General, there is no top bar: the sidebar has the traffic
  lights, back and forward, the site (a click brings up its whole address
  over the page) and the site's buttons above the tabs; the extensions are
  in the Extensions menu, as in Arc. A fresh install starts that way; an
  install that already has tabs, history or bookmarks keeps the top bar.
- A window with no tab shows ranges of mountains one behind the other, under a
  sky of calm lines (in light mode a sunset in haze); the light is held close
  in the sky and spreads over the land, a sun's in light mode and a moon's in
  dark. Other patterns: silk, waves, ripples, halo, ribbons, bands, and the
  mountains as ridge lines (`defaults write … welcome.pattern`). In all of them the light is
  brightest by the pointer, and the whole pattern glows up a little while the
  pointer moves, settling back when it rests (only a mask moves; still with
  Reduce Motion).
- Settings › General › Appearance: light or dark for Backlight alone, or as
  the Mac is; pages that follow the system's colours follow it too.
- In the sidebar, the tab in front and the pinned tabs sit on the same ground
  as the controls above them (Settings › General › Controls: faint plates by
  default, glass capsules, or plain), whose icons are a little softer until
  pointed at. A tab's menu has New Tab Below.
- Full screen uses every pixel: the same bars, the same edges. On a screen
  with a notch the top bar runs through the strip the menu bar would have,
  the notch in its middle, and the window's corners are the screen's own;
  the menu bar and the Dock are macOS's own, hidden until the pointer
  presses against the top or the Dock's edge; a click anywhere else in the
  strip beside the notch is the page's. The menu bar moves the top bar down
  below it while it is there. With the notch row in use, full screen still
  gets a desktop of its own (Mission Control, Stage Manager and the swipes
  between desktops see it as one).
- A page's own full screen (a video's) goes when Backlight is left, except
  with two screens: work on the other one and the video stays where it is; it
  goes when the app in front is on its screen.
- `⌘Q` is held to quit; a quick press only says so (Settings › General turns
  that off). Quit in the menu and in the Dock quits at once.
- Quitting, closing a window (`⇧⌘W`, the red button) and closing a group ask
  the pages first, as closing one tab does: if one says it holds something not
  saved, a question names it, and Stay takes you to it. A restart or a log out
  is not held up.
- A new tab starts as a field over the current page; the tab exists only
  once you enter an address or a search. Asked for with the New Tab row
  above the sidebar's tabs it goes first in the list, with the one below
  them, last.
- Private tabs sit beside ordinary ones. They share one cookie jar that is
  kept only in memory, never on disk, and goes when the app quits; they are
  never saved in the session.
- Several windows, each with its own tabs.
- Backlight menu › Keyboard Shortcuts…: every key the menus answer to, read off
  the menus as they are, with a search field, and what the pointer does with a
  key held.
- Tab groups: right click a tab › Add to Group (or drop it between a group's
  tabs). A group has a coloured name, which a click folds away, a line of its
  colour down its tabs and a small New Tab row at its end. They come back with
  the session.
- Profiles: a row of coloured dots above the pinned tabs, with the name of the
  one shown, in its colour, at the end of the row. Each profile has its
  own cookies and sign-ins, tabs, pinned tabs, groups, history and bookmarks;
  extensions, zoom and what sites may do are shared. The agent lists every
  profile's tabs, can open a page in another profile and show one.
- Split view: right click a tab (or a link) › Open Side by Side. Two pages
  share the window with a divider to drag; the one with the frame has the
  keyboard, and the address, Find, zoom and Picture in Picture follow it.
  Going to any other tab ends it.
- Translate Page, from the address field or a page's menu: by Google, which
  is sent the page's text, or by the system's own translation on this Mac, as
  chosen in Settings; text by text in the page, and back with one more press.
  On this Mac, a language not downloaded yet is pointed to in System Settings. The
  agent always reads the page's own words.
- ⌘ held over a link for a moment shows the page it goes to, small, beside
  the link (`defaults write … preview.links -bool false` turns it off); ⌘-click
  still opens it behind, and so does Open Link in New Tab in a link's menu
  (Open Link in New Tab and Show It brings it to the front; Settings › Tabs ›
  Open links in new tabs behind turns both the other way).
- Develop › Keep These Settings for This Site: a site's user agent, colour
  scheme and switches (JavaScript, images, styles, same-origin and file
  restrictions) kept for it, put on a tab as it goes there and taken off as it
  goes elsewhere; Settings › Tabs lists them.
- Peek: Shift-click a link (or Peek at Link in its menu) to see its page in a
  panel over the one you are reading, which stays where it was. Esc, ⌘W, a
  click beside the panel or its cross puts it away; its other button keeps it
  as a tab beside this one, loaded as it is.
- Import (Settings › Import, File menu): bookmarks and all of the
  history from Chrome and what is built on it, Safari and Firefox; and, from
  Chrome and its kin, a password file (CSV) to hand to a password manager.
- YouTube is told it is Safari, what Backlight is. Settings › Tabs can tell it
  Chrome instead, for its Download (Premium, in the video's … menu): only its
  servers are told so, the page's own script is told the truth, as YouTube's
  check of the browser expects (a switch under it tells both). If YouTube
  still stops a video at about 0:45, the tab goes back to Safari by itself and
  the video goes on where it stopped.
- Ads and trackers, YouTube's ads included, are blocked by uBlock Origin
  Lite, the Safari extension that comes with its app from the App Store.
  Backlight adds it when that app is on the Mac, running it from a copy of
  the app's files that keeps WebKit from compiling its rules anew at every
  launch; the first launch without it asks whether to get it, and with a
  yes it is added as soon as it is there (Settings › Privacy turns that off). Its button in the
  top bar turns it off for a site; "Block ads" in Settings › Privacy stops it
  everywhere and keeps its settings for later; removed, it stays removed.
- Tabs off screen are frozen: no script, no timers, nothing lost. After 15
  seconds by default (frozen at once, a page keeps the graphics it drew for the
  screen, about 40 MB a page); Settings › Tabs can freeze right away or wait up
  to an hour. After six
  hours off screen, or when memory runs short, a tab is unloaded and comes
  back where it was. Tabs holding unsent typing, sound or a call are left
  alone, and a site can be kept awake (the sun in the top bar).
- In a window, the sidebar also comes out when the pointer leaves through the
  window's left edge, and stays while the pointer is just past it.
- History, bookmarks, downloads and archived tabs, each a searchable panel
  over the page (as are Settings, Keyboard Shortcuts and About; a click beside
  one closes it). Bookmarks go in folders (drag one onto a folder, or use its
  menu); import keeps the folders, and the Bookmarks menu shows them; the new-tab field suggests open tabs, bookmarks and history.
  A word needn't be typed whole: its letters in order ("gthub"), or the
  initials of two words ("gh bs"), find it too, after what matches whole.
  Bookmarks › Bookmark All Tabs… keeps the window's pages in a new folder.
- View › Clear Site Data and Reload… removes what the site in front keeps
  (cookies, storage, caches) and loads it again; Window › Keep Window on Top
  keeps a window above other apps' windows.
- The web cache is kept under a limit (Settings › Privacy, 250 MB unless
  changed) and emptied when it passes it (the pages' files only: what sites
  and extensions keep stays); what an extension stored goes when the
  extension is removed.
- File › Reopen Closed Window brings back the last window closed, with its
  tabs and profiles, one at a time for the last ten (Clear History forgets
  them). In a window whose profile shown has no tabs while another's has,
  `⌘W` says so and leaves the window open; `⇧⌘W` closes it.
- Tabs opened from a link sit under the tab they came from. Closing the tab
  shown goes back to the one shown before it, not to its neighbour.
- Picture in picture, the system's own: just the video, in a borderless
  window you can resize, the page staying where it is (`⇧⌘P`). A video
  playing goes into it by itself when you leave its tab or the window
  (another desktop, minimized), and comes back when you return.
- Google searches carry the Mac's language and region, so a VPN doesn't
  switch results to another country.
- Extensions on WebKit's own extension engine: from the Chrome Web Store
  (signature checked), from a folder, or a Safari extension loaded from
  inside the app it came with. Chrome extensions can talk to apps on this
  Mac the way they do in Chrome (Bitwarden's Touch ID through its desktop
  app).
- An address typed as http is tried over https first, falling back to http
  when the site has none; tracking parameters (`fbclid`, `gclid` and the
  like) come off the links you follow, from the list macOS keeps for Safari.
- Every request carries Global Privacy Control (`Sec-GPC: 1`, and
  `navigator.globalPrivacyControl`): a signal that tells a site not to sell or
  share your data. Settings › Privacy turns it off, from the next page on.
- A tab put to sleep keeps its session storage (every origin, frames included)
  and gets it back when it wakes; the copy lives in memory only and is not made
  for private tabs.
- Notifications from the sites you allow (WhatsApp, Gmail, Discord…) go to
  Notification Center; a click brings their tab forward. Each site asks once
  and is remembered (never for a private tab); Settings › Privacy takes it
  back. Only while the site is open in a tab: there is no push to a closed
  one.
- Find in the page (`⌘F`): a small field at the page's top right, every
  match marked and counted, `⌘G` and `⇧⌘G` for the next and the one before.
- Updates:
  Backlight menu › Check for Updates…, and once a day by itself unless
  Settings › General turns that off, it asks github.com for the latest release
  and, if its version number is higher than the running one's (0.6.0 over 0.5.3;
  the time anything was built plays no part), says so on a pill that takes
  neither the keyboard nor the page, and keeps a row at the foot of the sidebar
  and in the Backlight menu until it is in or skipped (the row's cross); with the
  check turned off nothing is said at all. Either shows the notes and
  Update, which downloads the zip, checks it against the SHA-256 GitHub gives for
  the file, opens it, checks that the app in it has this app's identifier and
  the release's version and that its signature holds together, puts the old app
  in the Trash and the new one in its place. It goes in while Backlight runs, or
  with a restart when the part that stays changed. Nothing is installed without
  your say. A check that fails is tried again an hour later at the earliest, and
  two weeks without an answer are told.
- `⇧⌘C` copies the address without what only tracks you (utm_…, fbclid,
  gclid, a site's share codes such as Instagram's igsh or YouTube's si; a
  video's `t`, a search's `q` and the like are never touched), unless Settings ›
  Privacy turns that off; `⌥⇧⌘C` (⌥ held in the Edit menu) copies it as it is,
  and the pill says how many parameters came off. The pill that says so holds two buttons for
  a moment: a QR code of the address (a card under the pill, "Copy Image" for
  the code as a picture) and AirDrop.
- `⇧⌘S` asks which screenshot, on a pill with the keyboard on it (1, 2 or 3,
  or the arrows and Return; Esc cancels): what is in view, the whole page, or
  a part you choose and scroll through. All three go to the clipboard.
- `⇧⌘R` reloads the page without the cache (`⌘R` is the ordinary reload).
- The whole page (Edit › Copy Page Screenshot) is copied top to bottom as one picture. Pictures that
  wait to be scrolled to are asked for first, the page is put back where it was,
  and the drawing runs off the main thread within a pixel budget (a very long
  page is drawn at less than full density, and says so).
- The scrolling one (Edit › Scrolling Screenshot…) is for the part of a page you scroll through:
  drag over the part to capture (a click or Return takes all of the view), scroll as
  far as you like, up and down, then Return (or Done) puts it together as one picture
  on the clipboard (Save in the toast puts it in Downloads); Esc leaves it. The page
  says how far it has scrolled, so the pictures are checked against that and not
  searched for a fit (a page that cannot say, such as a frame of another site, is
  looked at by comparing the pictures); what sticks to the window, a header or a
  button in a corner, comes once, at the ends of the page; and a scroll that goes
  further than the part is high is taken back over the gap. The scroll is slowed
  while it is on, the sidebar and the top bar (and, in Backlight's own full screen,
  the menu bar and the Dock) do not come out at the edges, and rows already captured
  show as a lighter column. macOS keeps the very top row of the screen for itself:
  begin a row lower, or drag up to the edge. The picture is limited to the same pixel
  budget as the whole page's.
- Reader (`⌥⌘R`, and a button in the top bar when the page has an article):
  the article on its own, light, sepia, dark or following the system, serif or
  sans, five sizes, three widths. The page is read, never touched: a script
  in an isolated world only reads, and hands back text made of a short list of
  tags (no scripts, styles, frames, forms or classes of the site's). That is
  shown in a second web view with JavaScript off and a content security policy
  that lets in nothing but pictures. Only a page that has an article offers it
  (a front page, a list, a bot check do not), found once the page has loaded,
  in a few milliseconds. Esc closes it; Find, links (`⌘`-click for a new tab)
  and the screenshots work in it.
- Dark pages (Settings › General, off until turned on): a page that stays
  white while macOS is dark gets dark colours of its own, pictures untouched;
  a site that already has a dark look is left alone, which is measured, not
  read off what the site says. Some pages break (a hero over a picture, say):
  the button in the site's tools, or `⇧⌘D`, takes it off for that site, `⌥⇧⌘D`
  pauses it for all of them until pressed again or Backlight quits. Settings
  lists the sites set by hand. Needs the private WebKit call that takes one
  world's scripts out of a page (`_removeAllUserScriptsAssociatedWithContentWorld:`),
  so it touches no extension's script; without it the setting isn't offered.
- Download button (Settings › General, no sites until you add some): on a
  listed site (and its subdomains) a small button comes up over a large photo or
  video while the pointer is on it, even under a transparent layer the site puts
  over its pictures and inside a web component's open shadow root (Reddit's player is one), in the page or in a player's frame (most players are
  in one). It saves the largest picture the page offers for it, or the video's
  file, through the Downloads panel, on the page's own session. A video a site
  sends in pieces (a `blob:` address, as most do) is put together from what the
  page loaded: on a listed site Backlight notes the playlists and video files
  the page asks for (WebKit's private `_resourceLoadDelegate`; only their
  addresses, kinds and sizes, nothing put into the page), and the button then
  fetches an HLS playlist's pieces (its best quality, AES-128 ones decrypted)
  or the picture's and the sound's files, as the page would, and joins them
  into one mp4 with the Mac's own AVFoundation. A page keeps several videos
  loaded ahead (Instagram's reels hold nine at once), so the files are matched
  to the one you pressed by its length and picture size, which each file says
  in its first kilobytes (its ftyp, moov and sidx boxes; MP4Probe.swift), and
  its sound by its length (a file that holds both, as TikTok's do with the sound's
  track first, is read to its last track); a playlist of that length is looked for
  the same way.
  Play the video for a moment first, so the page has loaded what it needs.
- A speaker on a tab that makes sound, in the sidebar and the top bar, turns
  it off; Tab › Mute This Site keeps a site quiet (Settings › Tabs lists them).
  A tab that plays out of sight keeps its timers at full pace, until ten
  seconds after its sound stops, so a web player goes on to the next song by
  itself (WebKit slows a hidden page to one timer turn a second).
- A tab on a call has a camera and a microphone before its title, green and
  orange while live; a click pauses either and brings it back. A call goes on
  with the window covered by another app or another tab in front: its page
  counts as seen, keeps its timers at full pace, and Backlight stays out of
  App Nap until the call ends.
- Downloads can be paused, resumed, cancelled and restarted, with the speed and
  the time left. A new one shows its list under the downloads button for a few
  seconds (longer while the pointer is on it); a finished file can be moved to
  the Trash from its row (Finder's Put Back brings it back). A paused one, and the last hundred finished, are still there
  after Backlight is quit; a server that cannot go on from the middle starts
  the file again. Quitting while one is going asks first (not for an update,
  a restart or a log out). A finished file is marked as Backlight's web
  download, with its address in Get Info's Where from (none for a private
  tab's).
- Sites that keep a sign-in in a cookie with no expiry stay signed in across a
  relaunch, as in Chrome and Safari: those cookies (never a private tab's) are
  kept in the app's folder, readable only by you, a few seconds after they
  change and at quit, and put back before any page loads.
- The lock at the left of the address (an "i" where the page isn't secure)
  brings up the site's information: how it was fetched and by whose
  certificate (with the system's own viewer), what it was allowed (location,
  notifications; each can be taken back), what it keeps on this Mac (its
  cookies and stored data, which can be removed), and its zoom. Zoom is kept
  by site: `⌘+`, `⌘−` and the panel's buttons set it, and it comes back
  whenever a tab goes to the site (never remembered from a private tab).
  Certificates are checked by WebKit alone, off the main thread; Backlight
  only looks at one you chose to visit anyway, by its fingerprint.
- Develop and Debug menus in the menu bar, as in Safari, out of sight until
  Settings › General turns them on. Develop: the Web Inspector, its console,
  a page's source and resources, picking an element on it, recording its
  timeline; the inspector of an extension's background page; the user agent a
  tab introduces itself with (an iPhone, an iPad, Chrome, Firefox, or one
  typed in, which is remembered), a phone's, a tablet's or a typed-in size,
  a light or dark look; a tab without JavaScript, images or styles, without
  the same-origin policy, or without the limits on what a file may read; emptying the
  caches; WebKit's experimental features. Debug: WebKit's internal debugging
  features (compositing borders, repaint counters, the resource usage
  overlay…), the web process's number and crashing it, the page as a web
  archive. What is switched in them is kept and put on the pages opened
  after; "Reset All WebKit Features to Defaults" takes it back. Safari's own
  Debug menu has more (iCloud, CloudKit, AutoFill); that is Safari's, not
  WebKit's.
- AI agents can use it when you turn that on: Claude Code,
  the Claude app, Antigravity or any other that speaks the Model Context
  Protocol get tools for the tabs and the pages in them. See
  [Agents](#agents).

Private WebKit features are used, each only where WebKit has it:
`_suspendPage:` freezes tabs off screen (Settings › Tabs turns it off);
`_persistedSites` keeps WebKit's tracking prevention from deleting an
extension's own storage, which would stop its background worker; and
`_setAllowsPictureInPictureMediaPlayback:` with a script run as though
clicked (`_callAsyncJavaScript:…withUserGesture:`) gives picture in picture,
and `_setWindowOcclusionDetectionEnabled:` keeps a page whose video is in it
awake on another desktop, for the captions to go on (and a page an agent works
in, while it does); and when an extension's background fails to
start again after macOS ended its process, `_backgroundWebView`,
`_webProcessIdentifier` and `_terminateServiceWorkers` let Backlight end
the broken processes and start it afresh; and `_features` with
`_setEnabled:forFeature:` turn on `requestIdleCallback`, HTTPS first and
the removal of tracking parameters, which WebKit has but keeps off, and turn
off the holding of a page's animations to about 60 frames a second
(Settings › General); `_setDeveloperExtrasEnabled:` puts Inspect Element in a
page's right-click menu, which `_webView:contextMenu:forElement:` lets
Backlight arrange; `_setPageMuted:` and a key-value observer on `_isPlayingAudio` for the speaker
and its mute; `WKDownload`'s resume data for a paused download;
`_findString:options:maxCount:` with a `_findDelegate`
marks and counts what is looked for in a page (`_hideFindUI` takes the marks
away); the Develop and Debug menus: `_inspector` (`show`, `showConsole`,
`toggleElementSelection`, `showMainResourceForFrame:` with `_mainFrame`) for
a page's and an extension background's inspector, `_experimentalFeatures`,
`_internalDebugFeatures` with `_isEnabledForFeature:` and
`_setEnabled:forFeature:` for the features, `_setAuthorAndUserStylesEnabled:`
for a tab without styles, `_killWebContentProcess` and
`_webProcessIdentifier` for the web process. Outside WebKit, SkyLight's `CGSCopyManagedDisplaySpaces` and
`CGSCopySpacesForWindows` tell which way you went to another desktop, for a
video to fly into picture in picture from that side.

What it can't do: passkeys. WebKit gives them to a browser only with an
entitlement Apple grants on request, tied to a paid Developer ID.

## Building

Needs macOS 27 and the Command Line Tools (Swift 6.4); Xcode is not required.

    ./build.sh          # build/Backlight.app, ad-hoc signed
    ./build.sh debug    # the same from a debug build

`swift build` alone builds the executable. Since 0.9.11 there is one build:
the agent tools are always in it, off until Settings › Agents turns them on.

`build.sh` signs with a code-signing identity named "Backlight Local Signing"
(or "BasicShell Local Signing", the app's old name) if the keychain has one (a self-signed certificate is enough), so macOS keeps
the app's permissions (location, camera, microphone) from build to build;
otherwise it signs ad hoc, and macOS asks again after each build.

## Why this, and not Claude's browser, Claude in Chrome or ChatGPT's extension

What an agent can drive today, in one line each (as their makers describe them,
November 2026):

- **Claude's built-in browser:** a browser pane inside the Claude app, apart
  from your own browser, with sessions of its own; Claude drives it, and the
  app starts your dev server for it.
- **Claude in Chrome:** Anthropic's extension for desktop Google Chrome, in beta
  on the paid plans; Claude drives it through Chrome's debugger. Per site you
  approve what it may do ([permissions](https://support.claude.com/en/articles/12902446-claude-in-chrome-permissions-guide)),
  and sites in high-risk categories such as financial services are closed to
  it ([Anthropic](https://www.anthropic.com/news/claude-for-chrome)).
- **ChatGPT's extension:** OpenAI retired its Atlas browser in July 2026 and
  points to the ChatGPT extension for Chrome, Edge, Brave, Opera and Vivaldi;
  since October it can read and operate your open tabs, and the fuller agent
  work is in the ChatGPT app and its cloud browser
  ([TechCrunch](https://techcrunch.com/2026/07/09/openai-is-shutting-down-atlas-but-its-ai-browser-ambitions-are-still-growing/),
  [9to5Google](https://9to5google.com/2026/10/16/chatgpt-gets-deeper-google-chrome-integration-including-control-over-tabs/)).

What this one is, and each is measured or listed further down, under Agents:

- **Built to cost an agent fewer turns.** An agent's time goes to its own
  thinking and to waiting. Every click, key and fill comes back with what it
  changed on the page (what appeared, went or changed among the things to click
  or fill, or what is on the new page), so the next call needs no read in
  between. A thing is named by what it says or by a selector, looked for when
  the call is made, so one `batch` can go to a page, search and click, with
  `expect` to wait for the page to be so; `fill_form` fills a whole form,
  `search` uses a site's search, `read_pages` reads up to 25 addresses in one
  call; calls that arrive together run together (three 2 s waits take 2.4 s,
  not 7.3). Nothing is waited for by guessing: input is waited for until the
  page has taken it, and a click's effects until the page has gone quiet, which
  on 17 patterns of page reaction missed none and waited 43 ms where a fixed
  150 ms window missed 31 of 85 and waited 107 ms too long; a click takes 0.04
  s (it was 0.23). The list the agent is handed is short (its tool names, a
  line, its parameters), and `help` gives the rest one tool at a time.
- **Reads a page as an agent needs it, not as a person sees it.** A long page
  in windows that say what they hold; `find` for several things at once, with
  the closest names first; `read_page` with `since_last` for only what changed;
  a page's own JSON instead of its markup (`api`); the products a page
  declares (`structured`: name, price, stock); a screenshot the agent sizes,
  marks with numbers, takes a region or a whole page of (a `tile` at a time or
  an `overview`); the language a page is in; what is behind an open dialog;
  and `pick`: you point at an element and the agent is told its selector, its
  styles that aren't the default's, the React or Vue component it belongs to,
  its file, and the page's recent errors.
- **The whole browser, not only the page, and the developer's tools.**
  `history`, `bookmarks`, `downloads`, `clipboard`, `arrange` (pin, copy, sleep
  and move tabs, take one to a window), `extensions`, `save_page` (PDF or web
  archive), `selection`, `dialog` (the alert, confirm or prompt that stops a
  page until someone answers it), `storage` (cookies, local and session
  storage, databases), `inspect` (styles, box, HTML), `performance` (load
  timings, paints, slowest requests), `source` (the page as the site sent it),
  `block`, `render` (a tab without its JavaScript, images or styles),
  `site_info` (certificate, what was allowed), `network` with headers and
  bodies (secrets replaced), WebKit's own experimental and debugging
  `features`. And for a page on localhost as much as any: a slow, delayed or
  offline connection in the same tab (`throttle`), touch events (`resize` with
  `touch`), sliders and HTML5 drag and drop (`drag`). Backlight starts no
  program itself (a browser that could would hand a page's words more power);
  the agent that drives it has a shell of its own, starts your dev server with
  that, and opens the address here.
- **Yours to allow, to watch and to stop.** Off until you turn it on. Per
  site, once to read and once to click and type (or read only, or never), asked
  in Backlight when the agent first needs it, or set before it asks; Settings
  lists what agents have done; the tab it works in is framed and marked in the
  sidebar, with a Stop button that lets everything go. Password, card and
  one-time-code fields are never given and nothing is typed into one; private
  tabs are never listed; `upload` and `download` ask each time; a profile of
  its own ("Agent", with no sign-ins) is there when you don't want it in yours.
  These are rules of the program, not a model's judgement of each action.
- **Any agent, connected in a click.** The tools are an MCP server: Claude
  Code, the Claude app, Antigravity, or whatever else speaks MCP, with the
  model you already pay for. Settings › Agents › Connect adds Backlight to
  each of them and writes a skill for Claude Code on how to work in it without
  wasting turns. Each of the three above works with its own assistant only.
- **Your own browser, on WebKit, kept light.** Your tabs, your sign-ins and your
  extensions, with no second browser to sign in to and nothing to install in
  your browser. WebKit is the engine of Safari and of every browser on an
  iPhone or iPad; the two extensions run in Chrome and its cousins, so what an
  agent tests there is Blink. Clicks, keys and typing are AppKit's own events
  handed to the page's view, so tabs behind the one you look at work and your
  pointer stays where it is; pictures are drawn off the main thread; the tabs
  an agent opened are let go after two minutes.
- **No account, no subscription, nothing of its own on a server.** MIT
  licence; its program is the server, over a socket only your user can open.

The tools each one lists to its agent, side by side (a dash is no tool for it
in that list; Backlight's from its own, the other two's as Claude is shown them
in November 2026):

| | Backlight | Claude in Chrome | Claude's built-in browser |
|---|---|---|---|
| Read by numbers and names, click, type, scroll, hover, drag | yes | yes | yes |
| Run JavaScript, read the console and requests | yes | yes | yes |
| Batch several calls | yes (`optional`, `repeat`, `expect`) | yes | yes |
| Resize the page | yes | yes | yes |
| Upload files, record a GIF | yes | yes | — |
| Read many pages in one call, a page's own JSON, the products a page declares | yes | — | — |
| Pick an element for the agent (component, file, errors) | yes | — | — |
| History, bookmarks, downloads, clipboard | yes | — | — |
| Pin, copy, sleep and move tabs, take one to a window; list extensions | yes | — | — |
| Cookies and storage, element styles, load timings, page source | yes | — | — |
| Block requests, render without scripts, WebKit's own features | yes | — | — |
| Answer an alert or prompt, save a page as PDF | yes | — | — |
| A slow, delayed or offline network | yes | — | — |
| Touch events from clicks and drags | yes | — | a preset reports touch points; clicks stay mouse clicks |
| Used by an agent that is not Claude or ChatGPT | yes | — | — |

## Agents

Anthropic's own extension, Claude in Chrome, drives pages through Chrome's
debugger, which WebKit's extensions don't have. Backlight offers the same
things itself, as over 50 tools over the Model Context Protocol, with no key and no
account of its own: whichever agent you already use calls them (Claude Code,
the Claude app, Antigravity, or any other MCP client). Why you might want that
rather than Claude's own browser, Claude in Chrome or ChatGPT's extension is
the section before this one.

It is in every build (from 0.9.11 there is no build without it) and does
nothing until Settings › Agents turns it on.

Two things for working beside the agent: `pick`, and a page's right-click
menu › Pick Element for the Agent: you point at an element and the agent is
told its selector, role, text and HTML, the styles that aren't the default's,
the React or Vue components it belongs to (and their file, in a development
build) and the page's recent errors. And a profile of its own: with `open` the
agent says, task by task, whether a page goes in the profile shown (your
sign-ins) or in "Agent" (none, made the first time); Settings › Agents › Pages
the agent opens go in can fix it one way. Its tabs stay open when it is done
unless it closes them.

Turn it on in Settings › Agents, then connect from there: a button adds
Backlight to Claude Code (or copies the command, `claude mcp add --scope
user backlight -- …/Backlight.app/Contents/MacOS/Backlight --mcp`), another
writes it into the Claude app's settings, another into Antigravity's
(`~/.gemini/config/mcp_config.json`, which its command line, `agy`, and its
editor share), and a last one copies the entry for any other agent. The agent
starts Backlight's own program with `--mcp`; that speaks the protocol and
passes each call to the running browser over a socket in its folder that only
your user can open.

The agent is handed a short list: each tool's name, a line and its
parameters, so that the list stays small as the tools grow.
The whole description of any tool, what each parameter means and the limits,
is one call away: `help` (with `tool`; without, the list). Settings › Agents ›
Connect also writes a skill on how to work in Backlight without wasting turns,
to every agent that has Backlight: Claude Code (`~/.claude/skills/backlight`),
Codex and the ChatGPT app (`~/.agents/skills`), Antigravity.

The tools:

- `tabs`, `open`, `close`, `select`, `navigate`: the tabs in every window,
  asleep ones too (one is woken when an agent reads it). An address is a web
  page's or a file on this Mac's (`file://`, or a path). Every file counts as
  one site, "files on this Mac", asked about once like any other and listed in
  Settings with the sites; with bypass on, any file opens, unasked.
- `read_text`, `read_page`, `find`, `screenshot`: a page's text, what on it
  can be clicked or filled (each with a number to refer to it by), and a
  picture of it. A long page is read in windows (`offset`): the answer says
  which lines it has and where the rest is, so nothing is cut unsaid. `find`
  takes several things at once, puts the closest names first, says where
  controls that are called the same are (the card a button is on), and takes
  a regular expression; when it finds nothing it lists what the page has. A
  page that is not in English says what language it is in. Under an open
  dialog the controls behind it are marked, and a part of the page that
  scrolls by itself is said, with a point to scroll from.
- `click`, `hover`, `type`, `key`, `scroll`, `fill`: made as AppKit's own
  events and handed to the page's view, so the page takes them for real
  ones, the pointer stays where you have it, and it all works in a tab
  behind the one you are looking at.
- Fewer round trips, so the agent waits less on its own thinking: what a
  click, a key or a fill did comes back with it (what appeared, went or
  changed among the things that can be clicked or filled, or, on a new
  page, what is on it), `open` and `navigate` list what is on the page,
  `fill_form` fills a whole form and `search` uses the site's search in one
  call, and `read_pages` reads up to 25 addresses in one call, in tabs of
  their own (without pictures, video or fonts), then closes them: as many at
  once as the Mac is good for (half its cores, 5 at most, fewer when it is
  hot or saving power), and the next begins as soon as any one has finished.
- Nothing is waited for by guessing how long it takes. Input is given to the
  page and the call goes on when the page has said it took it (a listener in
  the page, since WebKit queues input events and a message sent after them
  could pass them); a load by the load's own events (the tab says when it
  begins and ends loading, also for a navigation a click decided on); `wait`
  and `expect` by a `MutationObserver` that wakes them when the page changes,
  not by looking every so often; a dialog, a file chooser and a download by
  theirs. What is left is a watchdog (for the event that never comes) and the
  one thing with no event of its own, whether a click's effects are over. That
  was a window of 150 ms without a change in the page; it is now a tracker put
  in the page (in its own world, the first time an agent acts in a document,
  so a page nobody works in pays nothing: about 0.1 microsecond more per
  timer). What was going on when the action began is background; what is
  started after it, by it or by anything it started (a timer up to 0.6 s, a
  frame, a request and its body, a transition, a picture), is waited for until
  it has run, then two turns of the page's event loop and 30 ms of no change.
  Tried against the window on 17 patterns of page reaction (a timer of 50 to
  400 ms, a chain of two, a fetch, a chain of fetches, an XHR, a picture, a
  transition, a debounce, a ticking clock): the window missed 31 of 85 runs
  (everything that reacted later than 150 ms after its last change) and
  waited 107 ms too long on average; the tracker missed none and waited 43.
  A page that does nothing is quiet in 40 ms, not 150. A request is waited for
  at most 0.4 s from when it began (a reaction fetches and renders within
  that; a beacon goes on much longer), the whole wait at most 0.5 s. A wait
  that went past the old 150 ms with something pending and then ended with no
  change at all was wasted: after two of those in a document, or two caps in
  a row with new work still starting, that document is noisy and gets the old
  window from then on (so the old 150 ms is the fallback, reached by what the
  page has shown rather than assumed up front: a cap of 150 from the start
  missed 33 of 64 reactions in the lab). What was still pending at a cap is
  background from then on.
  Limits: the main frame's timers only (another site's frame is covered by the
  30 ms), no sight of messages between tasks or of sockets, and the cap is paid
  when something pending never ends. With `expect` the call waits for what it
  names, not for this. It puts code in the pages an agent works in (timers,
  frames, `fetch` and XHR wrapped by proxies, so a page that asks a function
  for its source is told "[native code]", and found under a symbol, not a
  named global; nothing in other pages, and not in a page that has a password
  or card field, which are the ones that look hardest at what runs in them);
  Settings › Agents › Waiting chooses another way (`settle` lets an agent
  choose, until Backlight quits: it is told it may switch when an action
  comes back too early or late, or a page seems to mind the script):
  the Web Inspector, which puts nothing in the page, or the old 150 ms
  window. A determined detector can still tell the tracker
  (the proxy's source reads `function ProxyObject() { [native code] }`, and
  one symbol is on `window`).
- The Web Inspector way: a hidden inspector is connected to the tab the agent
  acts in (WebKit's `_inspector`), and what WebKit's own instruments say (timers
  set and fired, frames asked for, requests, layout and paint) is read from the
  inspector's page, Backlight's own, whose connection is hooked so that the
  frontend records nothing and Backlight is told only when it has decided.
  A finite CSS animation is asked for the way the inspector's console would
  (read only). The debugger is off, so a `debugger;` statement stops nothing;
  the page can tell it is being inspected, as with Safari's inspector open.
  On the lab of 17 patterns, through the agent's own clicks: none returned
  early, 47-86 ms after the page's own end (the tracker, 34-46 ms). It costs
  about 130 MB for each tab worked in, and 0.2 s the first time in a tab;
  the connection closes 8 s after the last action and WebKit gives the
  process back within a minute.
  A click is 0.04 s (it was 0.23; 0.16 with events alone), a hover 0.04
  (0.27), a `type` 0.04 (0.30), a read of a tab that was asleep 0.09 (0.35),
  and the default report now sees what a page adds 400 ms after a click, or
  after a fetch, where it did not.
- The browser is not held up for the agent: pictures are drawn and encoded on
  another thread at utility priority (a screenshot stalled the main thread for
  95 ms, an overview for 250; now 0), answers are written to the socket from
  another thread, and the socket's buffers are a megabyte, not a few
  kilobytes.
- The pill ("Agent at work", with Stop) shows while the agent is at work in
  the tab shown, with no line around the page (what it does is shown by its
  pointer; words changing in the pill cost each call 2 to 6 ms of redrawing), say "Agent done" 10 seconds after its last call
  (or at once when its program goes), and are gone 3 seconds later; the tab is
  let go after 2 minutes, not 10, each by a timer set when a call ends.
- The agent's pointer is drawn over the tab shown: it glides from where it
  was to what was clicked (a ring where it pressed, orange for a right
  click), draws a line along a drag, lights a filled field, says the keys
  (⌘A, ↩ Return; a character alone is just "Typing…") and how far a scroll
  went. The clicks themselves land at once: during a call what it did is
  only noted, and it is played once the agent pauses (50 ms without a call),
  a batch or a long form step by step, in 1.6 s at most. Measured with the
  model-free bench (7 quick calls, median of 30 rounds): 300.9 ms with the
  pointer, 299.7 without; drawn during each call it had cost 0.7 ms a call.
  A tab worked on out of sight draws nothing.
- Settings › Agents ticks each agent whose own settings have this Backlight
  (Claude Code, Codex, the Claude app, Antigravity, the skill), and warns
  when one has another copy of it or an older skill.
- A picture is the agent's to size: `screenshot` takes `max_width`
  and `quality`, `marks` (the refs drawn on what can be clicked, to answer
  with a number), and `full_page` with `tile` (one view of a long page at a
  time, 77 on a long article) or `overview` (all of it: a page too tall for
  one strip is laid out in numbered columns side by side, so it can still be
  read). A `region` or a `tile` is clickable too: its positions are in its own
  pixels, with the `picture` number the answer gives. `marks` keeps its
  numbers off each other and, with a `region`, draws only what is in it.
- Naming a thing without a ref: `click`, `hover`, `drag`, `type`, `fill`,
  `fill_form` and `scroll` take a `label` (what it says), or a CSS `selector`,
  with `role` and `nth`, looked for when the call is made, so one `batch` can
  go to a page, search and click. `expect` (`text`, `gone`, `selector`,
  `url_contains`) on an acting tool waits for the page to be so and fails if it
  is not. A number the page replaced by another of the same kind (a search box
  rebuilt as you type) still leads to the new one. `hover` says what
  appeared. `evaluate` takes `args`, values that need no quoting in the code.
- Calls that arrive together run together: a tool call is written to the
  socket as it comes and answered by its id, so an agent that sends three
  calls in a turn waits for the slowest, not the sum (three 2 s waits: 2.4 s,
  not 7.3). Calls that change or picture the same tab take turns (three
  clicks sent at once all landed, one after another); another tab goes on at
  once.
- `api` (developer tools): the fetch and XHR calls the page made, and what one
  gives, repeated as the tab's own session: its JSON as a shape and sample,
  or, with `path` and `fields`, just the values, one row each
  (`data.items[*]`, `[name, price.value]`). A site's own data instead of
  scraping its page; only the page's own site or what the page itself called
  is repeated, and a path that names a token or password is refused. A GET is
  repeated at once; a POST, PUT, PATCH or DELETE (a GraphQL query is a POST
  too, and one that only reads needs no asking) is repeated as the page sent
  it, its headers and body kept inside the page so the agent never sees a
  token, once the person says yes for that site (Allow Once, or Always on This
  Site; Settings › Agents › Ask me before it presses › Sending a request
  again turns the asking off, and the sites said yes to are listed under
  Always allowed, each with Ask Again). `body` sends another in its place. `read_page` with `since_last` says only what changed since the last
  `read_page` of that page. `batch` actions may be `optional` (go on if they
  fail) or `repeat` (until they fail: click Load more until it is gone).
- Reading less: `tabs` takes `from_tab`/`to_tab`, `yours`, `query` and
  `window`, and cuts long addresses; `read_text` takes `selector` or `main`,
  and `structured` gives the products a page declares (name, price, stock;
  JSON-LD, microdata, meta tags), and none for a page that declares none: a
  guess from the cards that show a price gave "Site Logo, 1,500 TL" for a
  product, so it is gone. `read_text` gives a line the page repeats once, marked
  (×N), and says when a page is mostly pictures with little text, so that the
  agent looks at it (`screenshot`) instead of reading an empty page: the agent
  reads a picture itself, which makes a text recogniser of Backlight's own
  (tried: its model took half a minute to load the first time) unnecessary;
  `read_pages` takes `main` and `structured` too. `evaluate` takes `timeout`
  (20 seconds, 120 at most). `open` and `navigate` list the first 15 controls.
- `table` (the page's tables as JSON rows, csv, tsv or markdown; merged cells
  spread, header rows named) and `codegen` (what was done in a connection as
  a shell script, with `--dry-run` skipping what changes something, or as
  json steps). `wait` can wait for a change of the page (`until_change`), and
  a click says what new text appeared after it. Shadow DOM is read and
  searched. Very large pages are cut by a time budget with a note, instead of
  hanging a read or a find.
- The same tools from a terminal: Backlight writes `~/.local/bin/backlight`
  (a small script that runs the app's own program), and adds that folder to
  the PATH in `~/.zprofile` or `~/.bash_profile` only if no shell file has it.
  `backlight --call click label=Order`, `backlight --mcp`. Exit codes: 0 done,
  1 the tool said no, 2 badly worded, 3 Backlight not reachable, 4 plain no.
  Looked after at launch and when an update goes in; Settings › Agents ›
  Command line turns it off and takes the script and the line away.
- `upload` (you are asked each time, with the files named), `dialog` (a
  page's alert, confirm or prompt, which Claude in Chrome can't get past), `wait`,
  `save_page` (PDF or web archive, into Downloads), `record` (a GIF of the
  tab).
- `drag` (sliders, sortable lists, canvases, text selection: the same real
  events; and where the page has an element with `draggable="true"` at the
  start, its own drag and drop: the page is sent `dragstart`, `dragenter`,
  `dragover`, `drop` and `dragend` as a script would, and the answer says
  whether anything took the drop),
  `screenshot` with a `region` (enlarged, to read small print), `key` with a
  `repeat`, and `batch` (several tools in one call, stopping at the first
  that fails).
- `resize`: the size the page is shown at (a phone's or a tablet's, or any: the
  page stands in a frame in the window, which keeps its own size), the light or
  dark look the page is told of, the zoom, and the way the browser introduces
  itself to sites (a phone's or a tablet's, or any user agent given). `desktop`
  fills the window again. `touch` (on with the phone and tablet presets, off
  with desktop): WebKit on a Mac has no touch events, so a script makes them: a
  page gets `TouchEvent`, `ontouchstart` (as a property and as an attribute),
  `maxTouchPoints` 5 and a coarse pointer for `matchMedia`, and what the
  agent's clicks and drags are made of (a press, moves, a release) is sent to it
  as `touchstart`, `touchmove` and `touchend` and as pointer events of type
  touch (Hammer.js, which reads those, saw taps, pans and swipes). Not made:
  `@media (pointer: coarse)` in a style sheet, more than one finger, scrolling by touch;
  and the events are a script's (`isTrusted` is false).
- `throttle` (developer tools): a tab's page on a slow, delayed or offline
  connection: `preset` 3g, dsl, edge, offline or none, or `bytes_per_second`
  and `latency_ms`. WebKit has no network conditions of its own (the inspector's
  were taken out in 2024, and the one in this macOS answers "not found"), so it
  is made with the Web Inspector's request interception: each request and each
  response is held and let go after the time the connection would take (half the
  delay on each way, and a response its `Content-Length` over the speed, as one
  link shared by all). It is the same tab, signed in as it was, at the same
  address, `localhost` and the addresses the page itself names included; the
  limit holds for the requests made from then on (reload to see a load that
  way) and ends when the agent lets the tab go. Measured on a local server: a
  1.5 MB file at a 300 kB/s limit took 5.2 s (287 kB/s), a 6 s delay took 6.2 s,
  offline failed the requests and lifting it brought them back. It is an
  approximation of a slow link, not one: a response comes at once after its wait
  (a page doesn't fill in gradually), one with no length (a stream, a chunked
  page) is held by the delay alone, and what is cached, in flight already or a
  WebSocket is not held. It needs the inspector connected to the tab (about
  130 MB while a limit is on, and the page can tell it is inspected), so it
  can't be done while the person has the inspector open on that tab.
- More of the page: `site_info` (whether the connection is secure, the
  certificate's holder, issuer and expiry, what the person allowed the site,
  its cookie count, the zoom, how the tab is set), `selection` (what you have selected), `screenshot` of
  the whole page (`full_page`), `wait` for text, a CSS selector, the address
  or a quiet network, `download` (into Downloads, asked each time), and
  `navigate` with `hard_reload`.
- Each off until you turn it on in Settings › Agents: `arrange` (pin,
  duplicate, sleep, move a tab, take it to a window), `clipboard`,
  `extensions` (list, reload, the problems WebKit reports for them, and with
  the developer tools on, what a background page writes to the console),
  `history`, `bookmarks`, `downloads`.
- For developers, behind "Developer tools": `console`, `network`, `evaluate`,
  `inspect` (an element's styles, box and HTML), `performance` (load timings,
  paints, slowest requests) and `block` (keep a tab from loading requests
  that match), `render` (a tab without its JavaScript, images or styles,
  put back when the agent lets the tab go) and `source` (a page as the site sent
  it, before its scripts ran; password and card fields' values replaced by
  `[hidden]`). Three more switches under it: request and response bodies in
  `network` (passwords, tokens, keys and cookies replaced by `[hidden]`), and
  `storage` (cookies, local and session storage, databases; a value only
  when asked, never an HttpOnly cookie's; clearing is asked first), and
  `features` (WebKit's experimental and debugging features, the same as the
  Develop and Debug menus' ones; a change lasts while an agent is connected and
  is taken back when it goes, and whatever touches privacy or security
  stays the person's alone).

What keeps it yours:

- Off until you turn it on. A private tab is never listed, read or touched.
- A call with no `tab` goes to the tab the agent opened last, never to the one
  you are looking at (it would have read it): for one of yours the agent gives
  the tab's number. `close` with `yours` closes only tabs the agent opened, not
  yours it was let into, and that does not lapse when the agent is quiet.
- Each site is asked about, once to read it and once to click and type
  there; an answer can be remembered, and Settings › Agents lists those.
- What is in a password, card or one-time-code field is never given, and
  nothing is typed into one, a card form in a frame from another site
  included. Signing in and paying stay yours. One exception, off until you
  turn it on (Settings › Agents › Let it fill passwords on my local server): a
  password field, never a card or a code, on localhost, 127.0.0.1, `.localhost`
  and `.test` addresses, asked once for each address, for testing your own app.
- A tab an agent works in is marked in the sidebar and framed while it is the
  one shown, with a Stop button: everything is let go, and nothing more is
  done until you say so.

Settings › Agents says what each part allows, in words, and lets you set a
site (read, read and ask before clicking, read only, read and act, or never),
add one before an agent asks, and see what agents have done since Backlight
opened.

It has a switch, "Bypass permissions", that turns the asking off, for work
you are watching: every site is then open to the agent, and so is any file on
this Mac, files go to pages, come down from them, and cookies are cleared,
unasked; what a page it works in asks (your location, to show notifications,
to open another app) is answered no, unasked; and every switch above
(clipboard, tabs, extensions, history, developer tools, bodies, storage,
WebKit features) is on while it is. The sites you said no to stay closed,
private tabs and password and card fields stay out of its reach, what
touches privacy or security among WebKit's features stays the person's, and
Stop still stops it.

A page can still try to talk an agent into things with text you don't see.
Asking per site and the Stop button are there for that; Anthropic's own
extension also checks each action with a classifier of theirs, which this
does not have. Keep it to sites you trust.

A frame from another site is reached by the picture and by position only:
its text and fields aren't listed.

## Network traffic

Besides the pages you open and their icons: a daily look at GitHub for a newer
Backlight (Settings › General turns it off), a daily look at the Chrome Web Store
for newer versions of the extensions you added from it, the text of a page you
have translated (to Google), and a crash report if you say yes to sending one.
All of it goes through the proxy of Settings › Privacy when one is set. uBlock
Origin Lite's lists come with its app, which the App Store keeps up to date. What an agent reads
of a page, when you let it, goes to that agent, which is to say whoever runs it (Anthropic for
Claude, Google for Antigravity), like
anything else you show it.

The macOS 27 SDK turns SwiftUI's `@State` into a macro whose plugin ships only
with Xcode, so views here store `State` by hand instead of using the attribute.

## Credits

Parts of Backlight (the address parser, the traffic-light
placement, the Safari user-agent handling, the WebSocket an extension's
worker gets, and the page script and colour engine of dark pages, in
`Dusk.swift` and `DuskColours.swift`) are adapted from
[Search](https://github.com/driceroland/Search) by Office Commun, under the
MIT license. See [LICENSE](LICENSE).
