# MyNotes

A notes app that lives in the Mac menu bar. Click the icon (or press a shortcut in any app), type, done.

## What it does

- **Quick capture** — click the menu bar icon, or press `⌃⌥N` anywhere, and start typing. The first line is the title.
- **Put the panel anywhere** — drag it by the handle along its top edge, or by the empty part of any of its top bars. It opens where you left it from then on; **Open Under the Menu Bar Icon Again** in the settings menu puts it back.
- **Topics, groups and colours** — a note can be in several topics and several groups at once, and can carry a colour label. The tag button above a note ticks them and makes new topics. List notes by date edited, date created or title, and group the list by date created, topic or group.
- **References inside the text** — paste a link, a file, a folder's path or a picture with `⌘V`, or drop one into a note. Each shows as a card right where you put it, with its own comment box, and pictures show as pictures. Drag a card by the handle at its top right to put it on another line (Backspace deletes it, cut and paste moves it too), drag the corner of a picture to make it larger or smaller, and write as many lines of comments as you like (`⌘↩` goes back to the note). A link shows a small preview picture of its website; **Show Previews of Websites** in the settings menu turns that off. A note can hold as many references as you like. `⌃⌥B` starts a note about the page open in your browser.
- **Links to emails** — drag an email from Apple Mail into a note, or select it in Mail and choose **Add → Email Selected in Mail**. The card carries the subject and opens that message in Mail; it is a pointer to the message, not a copy of it. The Add menu asks Mail which email is selected, so macOS asks once whether MyNotes may do that.
- **Pointers to files and folders** — a reference to a file keeps working after the file is renamed or moved on the same disk.
- **Formatting** — notes are Markdown. Buttons add bold, italic, headings, lists, checklists, code, quotes and tables, the text is styled as you type, and the **Formatted** view shows the note rendered (JSON is laid out with indentation).
- **Paste and copy with formatting** — rich text and HTML from Word, Pages, Mail, web pages or Claude paste in as Markdown with their headings, bold, italics, strikethrough, links, lists, code and tables; a spreadsheet's tab-separated cells become a table; Markdown tables are lined up. Code and plain words paste as they are, and `⌥⇧⌘V` always pastes plain text. Copying from a note gives other apps HTML and rich text (tables as tables) as well as the Markdown.
- **Tables** — the table button inserts one. `Tab` / `⇧Tab` move between cells (Tab after the last cell adds a row), `Return` adds a row, and right-click offers Add Row Above/Below, Add Column Left/Right, Delete Row/Column and Tidy Table. Tables are drawn in a fixed-width font so their columns line up, and are lined up again when the cursor leaves them (when they fit across the note).
- **Search** — `⌘F` looks through titles, the text of the notes, their cards (title, address and comment) and the names of topics and groups, ignoring case and accents. Several words find the notes that have all of them, best matches first (words in the title count most, then the text, cards, tasks and topics; recent, starred and VIP notes get a small lift). The list shows the line that was found, the words are marked in the note, and the first one is scrolled into view. A locked encrypted note is found by its title only.
- **Focused search** — narrow a search with fields, which the magnifying glass lists:

  | Write | Finds notes |
  |-------|-------------|
  | `title:budget` | with "budget" in the title |
  | `body:budget` | with "budget" in the text (not the title) |
  | `card:example.com` | with a card whose title, address or comment has it |
  | `topic:acme` | filed under a topic or group with that name |
  | `task:invoice` | with a task that mentions "invoice" |
  | `date:today`, `date:week`, `date:30d`, `date:dec`, `date:2026-11`, `date:18/12/2026` | edited that day or in that span |
  | `date:1/12..18/12`, `date:>1/12`, `date:<1/12` | edited between, after or before (dates are day first) |
  | `created:…` | made on that day or in that span (same forms as `date:`) |
  | `task:open`, `task:done`, `task:overdue` | with tasks to do, done, or late |
  | `due:week`, `due:20/12` | with tasks due then |
  | `has:picture`, `has:video`, `has:pdf`, `has:document`, `has:file`, `has:link`, `has:email`, `has:folder` | holding that kind of card (`-has:` leaves them out) |
  | `"two words"`, `-draft`, `-title:old` | with the phrase; without the word |
- **Tasks** — any checklist line (`- [ ] Call the bank`) is a task. Click its box, or press `⇧⌘U`, to tick it; Return starts the next one, and Return on an empty one ends the list. Right-click a task → **Due Date** to give it a date (Today, Tomorrow, Next Monday, In a Week, or a calendar), or end it with `due:20/12` (or `due:tomorrow`, `due:2027-01-15`). The date shows red once it has passed and orange on the day. The list and the bottom of a note show how many tasks are done; late ones are red.
- **Task board** — **Tasks** in the sidebar shows every task still to do. **By Note**: each note is an epic with a progress bar and its open tasks under it. **By Date**: every task together in Late, Today, Tomorrow, This Week, Later and No Date, each showing its note. Click a task's calendar to set or change its date. It shows your VIP and starred notes, or all of them, can show done tasks too, and has its own filter. Tick a task there, or click it to open the note at that line.
- **Encrypted notes** — the padlock encrypts a note with your notes password (AES-256-GCM, key derived with PBKDF2). An encrypted note locks again as soon as you move to another note or the panel closes, and when the Mac sleeps or the screen locks. Deleting one, or setting it to disappear, asks for the password first. A locked note still shows its title, topics and groups, so it stays organised; only the title is stored without encryption, and **Show Titles of Locked Notes** in the settings menu turns that off. The password is not stored and cannot be recovered.
- **VIP notes** — the crown keeps a note at the top of the list, whatever the sort order or grouping.
- **Disappearing notes** — a note can vanish after an hour, a day, a week, a month, three months, a year, or on a date you pick.
- **Several at once** — `⌘`-click or `⇧`-click notes to delete, file, colour, star, export or set them to disappear together.
- **Export** — everything, or just the selected notes, as Markdown files in folders, one Markdown file, or a JSON backup. A single note can also be saved as a file with any name, such as `notes.md` or `.env`.
- **Import from Mini Note** — brings in notes from Mini Note / Mini Note Pro with their dates and stars.
- **File reader** — Markdown, code, JSON, `.env` and other text files open inside the notes panel to read, edit and save, with a preview for Markdown and syntax colours for code. The sidebar's **External Files** section lists the files that are open and the ones opened lately. A text file attached to a note opens here too. Opening a picture, video or other file starts a note about it instead.

## AI agents on this Mac

Agents running on this Mac can search the notes and read them, with everything in them. This works with Claude Desktop, Claude Code, CortexOS and any other agent that speaks MCP (the Model Context Protocol).

- **Turn it on**: in the gear menu, choose **AI Agents on This Mac → Let AI Agents Read My Notes**. It is off until you turn it on.
- **Tools agents get**:
  - `search_notes`: the same search as the app, with `title:`, `date:`, `has:` and the rest, best match first (newest first when there are no words to rank by). Previews hide email addresses and anything that looks like a password or key, and file paths start at `~`.
  - `read_note`: one note in full. Its text has each attachment shown where it sits. Pictures come with the words found in them, and videos with their length and a frame. Up to 6 pictures and 3 video frames come as images. Files, links and emails come with their paths, addresses and comments.
  - `get_attachment`: one attachment in full. A picture comes at full size, a video as four frames. PDFs, Word and RTF documents and text or code files come as their text, and a folder as a list of what is in it.
  - `list_tasks`: tasks note by note, with each task's line, due date and whether it is late. It can be limited to VIP and starred notes or to a search, and can show open tasks, done tasks or both.
- **Changes, when you allow them**: with **Let AI Agents Add Notes and Edit Tasks** turned on (it is off until you turn it on), agents also get these tools:
  - `add_task`: adds a task after the note's last task.
  - `update_task`: ticks or unticks a task, changes its words, or sets or removes its due date. It takes the task's current words too, so a note that changed meanwhile is never edited in the wrong place.
  - `create_note`: makes a new note, optionally under an existing topic and starred.
  - `append_to_note`: adds text at the end of a note.

  Changes are made by the app itself, through a socket in the notes folder that only your user account can open. They show at once in an open note and cannot clash with your typing.
- **What is never shared or changed**: encrypted notes (not even their titles) and the Trash.
- **Only this Mac, only while MyNotes is open**:
  - Claude Desktop and Claude Code start the helper `MyNotes.app/Contents/MacOS/mynotes-mcp` themselves and talk to it over stdin and stdout.
  - CortexOS connects to an address. While sharing is on, MyNotes runs the helper on `http://127.0.0.1:47823/mcp`. It listens on 127.0.0.1 only, refuses requests from web pages, and every request must carry the access key as `Authorization: Bearer <key>`.
  - The address goes away when MyNotes quits. The helper Claude starts asks the app before every answer, and refuses while MyNotes is closed.
- **Connecting**: the menu's **Copy Setup for Claude Code / Claude Desktop / CortexOS** items copy what to paste, and **Copy Access Key** copies the key. For CortexOS, add the copied server entry with `/mcp add` or under `mcp_servers.servers`, and store the key as the secret `MYNOTES_ACCESS_KEY`. **Make a New Access Key** replaces the key.
- **Which agents can see images**: Claude receives pictures and video frames as images. CortexOS keeps only the text of tool results today, so it gets the words read from pictures, the descriptions and the file paths.

## Shortcuts

| Keys | What happens |
|------|--------------|
| `⌃⌥N` | New note, from any app |
| `⌃⌥B` | New note about the page open in your browser |
| `⌃⌥M` | Show or hide the panel |
| `⌘N` | New note (panel open) |
| `⌘V` | Paste a link, file or picture as a reference, or text with its formatting and tables (`⌥⇧⌘V` pastes plain text) |
| `Tab` / `⇧Tab` | Next / previous cell in a table |
| `⇧⌘U` | Tick or untick the tasks on the selected lines |
| `⇧⌘S` | Save the open note as a file |
| `⌘F` | Search notes; with a file showing, find in the file |
| `⌘S` / `⌘W` | Save / close the file being shown |
| `⌘O` | Open a file |
| `Esc` | Close the panel |

Right-click the menu bar icon for export, import and settings. **MyNotes Help** in the gear menu shows the welcome note, which explains all of this inside the app. Drag the lines between the columns to resize them.

## Build and run

Needs Xcode (Swift 5.9 or later) on macOS 14 or later.

```bash
Scripts/build-app.sh --install
```

That builds `build/MyNotes.app`, copies it to `/Applications` and starts it. Without `--install` it only builds.

Run the tests with:

```bash
swift test
```

## Where your notes are kept

`~/Library/Application Support/MyNotes/notes.json` — one readable JSON file. Encrypted notes are stored in it as ciphertext; everything else is plain text.
`notes.backup.json` beside it is a copy of the last file that loaded without problems.
Pictures pasted from the clipboard are saved in the `Attachments` folder beside it. Preview pictures of websites are kept in the `Previews` folder; to make one, MyNotes loads the linked page once (none are made for encrypted notes).

Deleted notes wait in the Trash for 30 days. A disappearing note goes to the Trash when its time comes; this can be changed to "delete immediately" from the gear menu.

## Layout of the code

- `Sources/MyNotesCore` — notes, storage, search (`SearchQuery.swift` reads the search field, `NotesStore` ranks the results), tasks (`Tasks.swift`), encryption, expiry, export, the Mini Note importer, the Markdown renderer and the syntax highlighter. No interface code; covered by the tests.
- `Sources/MyNotesAgent` and `Sources/mynotes-mcp` — the read-only helper for AI agents: MCP over stdio and over HTTP on 127.0.0.1, search, reading notes and their attachments (pictures, video frames, PDF and document text, words in pictures).
- `Sources/MyNotes` — the menu bar panel (`Views/`), the file reader (`Reader/`) and the app wiring.

## License

MyNotes is released under the MIT License. See [LICENSE](LICENSE).
