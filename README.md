# MyNotes

A notes app that lives in the Mac menu bar. Click the icon (or press a shortcut in any app), type, done.

## What it does

- **Quick capture** — click the menu bar icon, or press `⌃⌥N` anywhere, and start typing. The first line is the title.
- **Topics, groups and colours** — a note can be in several topics and several groups at once, and can carry a colour label. The tag button above a note ticks them and makes new topics. List notes by date edited, date created or title, and group the list by date created, topic or group.
- **References inside the text** — paste a link, a file, a folder's path or a picture with `⌘V`, or drop one into a note. Each shows as a card right where you put it, with its own comment box, and pictures show as pictures. Drag a card by the handle at its top right to put it on another line (Backspace deletes it, cut and paste moves it too), drag the corner of a picture to make it larger or smaller, and write as many lines of comments as you like (`⌘↩` goes back to the note). A link shows a small preview picture of its website; **Show Previews of Websites** in the settings menu turns that off. A note can hold as many references as you like. `⌃⌥B` starts a note about the page open in your browser.
- **Links to emails** — drag an email from Apple Mail into a note, or select it in Mail and choose **Add → Email Selected in Mail**. The card carries the subject and opens that message in Mail; it is a pointer to the message, not a copy of it. The Add menu asks Mail which email is selected, so macOS asks once whether MyNotes may do that.
- **Pointers to files and folders** — a reference to a file keeps working after the file is renamed or moved on the same disk.
- **Formatting** — notes are Markdown. Buttons add bold, italic, headings, lists, checklists, code and quotes, the text is styled as you type, and the **Formatted** view shows the note rendered (JSON is laid out with indentation).
- **Search** — `⌘F` looks through titles, the text of the notes, their cards (title, address and comment) and the names of topics and groups, ignoring case and accents. Several words find the notes that have all of them; notes with the words in the title come first. The list shows the line that was found, the words are marked in the note, and the first one is scrolled into view. A locked encrypted note is found by its title only.
- **Encrypted notes** — the padlock encrypts a note with your notes password (AES-256-GCM, key derived with PBKDF2). An encrypted note locks again as soon as you move to another note or the panel closes, and when the Mac sleeps or the screen locks. Deleting one, or setting it to disappear, asks for the password first. A locked note still shows its title, topics and groups, so it stays organised; only the title is stored without encryption, and **Show Titles of Locked Notes** in the settings menu turns that off. The password is not stored and cannot be recovered.
- **VIP notes** — the crown keeps a note at the top of the list, whatever the sort order or grouping.
- **Disappearing notes** — a note can vanish after an hour, a day, a week, a month, three months, a year, or on a date you pick.
- **Several at once** — `⌘`-click or `⇧`-click notes to delete, file, colour, star, export or set them to disappear together.
- **Export** — everything, or just the selected notes, as Markdown files in folders, one Markdown file, or a JSON backup. A single note can also be saved as a file with any name, such as `notes.md` or `.env`.
- **Import from Mini Note** — brings in notes from Mini Note / Mini Note Pro with their dates and stars.
- **File reader** — Markdown, code, JSON, `.env` and other text files open inside the notes panel to read, edit and save, with a preview for Markdown and syntax colours for code. The sidebar's **External Files** section lists the files that are open and the ones opened lately. A text file attached to a note opens here too. Opening a picture, video or other file starts a note about it instead.

## Shortcuts

| Keys | What happens |
|------|--------------|
| `⌃⌥N` | New note, from any app |
| `⌃⌥B` | New note about the page open in your browser |
| `⌃⌥M` | Show or hide the panel |
| `⌘N` | New note (panel open) |
| `⌘V` | Paste a link, file or picture as a reference (`⌥⇧⌘V` pastes it as plain text) |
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

- `Sources/MyNotesCore` — notes, storage, encryption, expiry, export, the Mini Note importer, the Markdown renderer and the syntax highlighter. No interface code; covered by the tests.
- `Sources/MyNotes` — the menu bar panel (`Views/`), the file reader (`Reader/`) and the app wiring.
