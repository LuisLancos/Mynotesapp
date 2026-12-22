import CryptoKit
import Foundation

/// The note that explains MyNotes: a new library starts with it, and Help shows it.
public enum WelcomeNote {
    public static let text = """
        Welcome to MyNotes

        Click the note icon in the menu bar, or press ⌃⌥N in any app, and start typing. The first line of a note is its title. Esc closes the panel, and the pin above the list keeps it open while you use other apps. Drag the panel by the handle along its top edge to put it where you like; it opens there from then on, and **Open Under the Menu Bar Icon Again** in the gear menu puts it back.

        ## Organise your notes

        - **Topics and groups** — the tag button above a note files it under as many topics and groups as you like. The + at the bottom left makes new ones.
        - **Colours** — the circle at the top right of a note gives it a colour label.
        - **Star and VIP** — the star marks a note, and the crown keeps it at the top of the list whatever the order.
        - **Order** — the ⇅ button sorts the list by date edited, date created or title, and groups it by date created, topic or group.
        - **Search** — ⌘F looks through titles, the text of your notes, their cards (title, address and comment) and topic names. Type several words to find notes that have all of them; the best matches come first. The list shows the line that was found, and the words are marked in the note. The magnifying glass lists the ways to narrow a search.
        - **Several at once** — ⌘-click or ⇧-click notes to delete, file, colour, star or export them together.

        ## Focused search

        - **title:budget** — only in titles. **body:budget** — only in the text of notes. **card:** — in cards. **topic:** — in topic and group names. **task:** — in tasks.
        - **date:today**, **date:week**, **date:30d**, **date:dec**, **date:18/12/2026**, **date:1/12..18/12** — edited on that day or in that span. **created:** works the same way for the day a note was made. **date:>1/12** means after, **date:<1/12** before.
        - **task:open**, **task:done**, **task:overdue** — notes with such tasks. **due:week** — tasks due this week.
        - **has:picture**, **has:video**, **has:pdf**, **has:document**, **has:file**, **has:link**, **has:email**, **has:folder** — notes holding that kind of card. **-has:picture** leaves them out.
        - **"two words"** keeps words together, and **-word** leaves out notes that have it.

        ## Tasks

        - **Write one** — start a line with "- [ ] ", or use the checklist button. Return starts the next task; Return on an empty one ends the list.
        - **Tick it** — click its box, or press ⇧⌘U on the line. A note shows how many of its tasks are done, in the list and at the bottom.
        - **A date** — right-click a task → **Due Date**: Today, Tomorrow, Next Monday, In a Week, or Pick a Date… to choose on a calendar. **Remove Date** takes it away. You can also type it: end a task with **due:20/12** (or due:tomorrow, due:2027-01-15). The date is red once it has passed and orange on the day.
        - **Tasks** in the sidebar shows every task still to do as a board. **By Note** lists them note by note: each note is a project and its tasks are listed under it. **By Date** lists them all together by when they are due: Late, Today, Tomorrow, This Week, Later, and No Date. It shows your VIP and starred notes, or all of them. Tick a task there, click it to open the note at that line, or click its calendar to give it a date or change it.

        ## Links, files and pictures inside a note

        - **Add one** — paste a link, a file, a folder's path or a picture with ⌘V, drop it on the note, or use **Add** above the text. It shows as a card right where you put it. ⌥⇧⌘V pastes as plain text instead.
        - **Emails** — drag an email from Mail into a note, or select it in Mail and choose **Add → Email Selected in Mail**. The card opens that email in Mail.
        - **Comment on it** — every card has a box for your comments, with as many lines as you like. ⌘↩ takes you back to the note.
        - **Move it** — drag the ≡ handle at the card's top right to another line. Backspace deletes a card, and ⌘Z brings it back.
        - **Resize a picture** — drag the round handle in its corner. Double-click the handle for the usual size.
        - **Website previews** — a link shows a small picture of its site. The gear menu turns this off.
        - **From your browser** — ⌃⌥B starts a note about the page open in your browser.

        ## Formatting

        Notes are Markdown. The buttons above the text add bold, italic, headings, lists, checklists, code, quotes and tables, and the text is styled as you type. **Formatted** shows the note laid out for reading.

        - **Paste with formatting** — text copied from Word, Pages, Mail, a web page or Claude keeps its headings, bold, italics, links, lists and tables. A spreadsheet's cells come in as a table. ⌥⇧⌘V pastes the plain words instead.
        - **Copy with formatting** — copy from a note and paste into Word, Mail or Pages: it arrives formatted, tables as tables. Apps that take plain text get the Markdown.
        - **Tables** — the table button adds one. Type in a cell, press **Tab** for the next cell (and a new row at the end), **⇧Tab** to go back, and **Return** for a new row; Return on an empty last row leaves the table. Columns line up when you move on. Right-click a table to add or delete rows and columns.

        ## Read and edit files

        Markdown, code, JSON, .env and other text files open inside this panel, where you can edit and save them. ⌘O opens a file, ⌘S saves it and ⌘W closes it. **External Files** in the sidebar lists the files that are open and the ones you opened lately. A text file attached to a note opens here too.

        ## Private and temporary notes

        - **Encrypt** — the padlock encrypts a note with your notes password. An encrypted note locks as soon as you move to another note or this panel closes, and asks for the password when you next open it. A locked note still shows its title, topics and groups; the gear menu can hide the titles. Deleting an encrypted note asks for the password too. The password is not stored anywhere, so a forgotten one cannot be recovered.
        - **Disappearing notes** — the hourglass makes a note vanish after an hour, a day, a week, a month, or on a date you pick.
        - **Trash** — a deleted note waits in the Trash for 30 days.

        ## AI agents on this Mac

        Agents such as Claude Desktop, Claude Code and CortexOS can search your notes and read them, with their pictures, videos, files, links and emails. They can also list your tasks. If you allow it, they can add notes, add text to a note, and add, tick and change tasks.

        - **Turn it on** — gear menu → **AI Agents on This Mac** → **Let AI Agents Read My Notes**. To let agents make changes too, also turn on **Let AI Agents Add Notes and Edit Tasks**.
        - **Only here, only while open** — agents reach your notes only from this Mac, and only while MyNotes is open. Quitting MyNotes ends their access. Encrypted notes and the Trash are never shared or changed.

        **Connect Claude Desktop**

        1. In MyNotes: gear menu → **AI Agents on This Mac** → **Copy Setup for Claude Desktop**.
        2. In Claude Desktop: **Settings → Developer → Edit Config**. This opens claude_desktop_config.json.
        3. Paste what you copied inside **"mcpServers": { … }**. If the file is empty, write **{ "mcpServers": { } }** first and paste between the inner braces.
        4. Save, then quit and reopen Claude Desktop. MyNotes shows in its list of tools; ask, for example, "Search my notes for the launch plan".

        **Connect Claude Code**

        1. In MyNotes: gear menu → **AI Agents on This Mac** → **Copy Setup for Claude Code**.
        2. Paste the command into Terminal and press Return. It is needed only once.
        3. Start Claude Code again. **/mcp** lists MyNotes.

        **Connect CortexOS**

        CortexOS connects to an address on this Mac, which MyNotes keeps open while it runs: **http://127.0.0.1:47823/mcp**.

        1. In MyNotes: gear menu → **AI Agents on This Mac** → **Copy Access Key**. Save the key in CortexOS as the secret **MYNOTES_ACCESS_KEY** (in its Vault, or as an environment variable of the engine).
        2. Add the MCP server as a space administrator: **/mcp add**, with the name **mynotes**, the address above, transport **http** and bearer authentication using **MYNOTES_ACCESS_KEY**. Or use **Copy Setup for CortexOS** and paste the entry under **mcp_servers → servers** in the company's config.json.
        3. Run the connection test (**/mcp test mynotes**), then grant the MyNotes tools to the teams that should use them.
        4. If CortexOS runs in Docker, use **http://host.docker.internal:47823/mcp** as the address.

        CortexOS keeps only the text of what tools return, so it gets the words read from pictures and descriptions of videos rather than the images themselves.

        **What agents can do**

        - **search_notes** — the same search as the app, with title:, body:, date:, has: and the rest.
        - **read_note** — a whole note, with its attachments in place.
        - **get_attachment** — one picture, video, PDF, document, folder or link in full.
        - **list_tasks** — tasks note by note, late ones first.
        - **add_task**, **update_task**, **create_note**, **append_to_note** — the changes, when you allow them.

        **Make a New Access Key** in the same menu replaces the key; give the new one to CortexOS.

        ## Export and import

        The gear at the bottom left exports everything, or just the selected notes, as Markdown or JSON, and imports your notes from Mini Note. ⇧⌘S saves the open note as a file.

        ## Shortcuts

        - ⌃⌥N — new note, from any app
        - ⌃⌥B — new note about the page open in your browser
        - ⌃⌥M — show or hide this panel
        - ⌘N — new note
        - ⌘F — search your notes, or find in the file being shown
        - ⌘V — paste a link, file or picture as a card, or text with its formatting and tables
        - ⌥⇧⌘V — paste the plain words
        - Tab, ⇧Tab — next and previous cell in a table
        - ⇧⌘U — tick or untick the tasks on the selected lines
        - ⇧⌘S — save the open note as a file
        - Esc — close the panel

        You can delete this note. **MyNotes Help** in the gear menu brings it back.
        """

    /// Fingerprints of the welcome notes of earlier versions, so that one nobody has edited can be brought up to date.
    private static let earlier: Set<String> = [
        "fa28be94d70f325dfc595493f1eda54921c4782c078906fbae7e9ebebaa7761d",
        "20038b90d65addf753838d815105913e1a3705c8d2fc29845f31168eca109a25",
        "28bd18c3bc2225f86ac599e5c0152976520841d97f46814e51de28f9e2e4d08a",
        "5f47bb586c80a20583334b2d553a7620b6547e47246cd3e44d998d8ecf795f87",
        "6cc1cc2527b9d622752c06610642db5fe3491a43003f840102f4fa1142ba76de",
        "7a0d8b462352770a0dafc130842641389940b52f1c7c91e884452d726e16e046",
        "e58a23f592aef0f77f897b1e2f33a6d2a4cbce061b23b7ba33983799dc8c6598",
        "9b0bd2033f67c2748dbc4553d432764c0ee3d7dc9ef57fcb9f664d11a9760921",
        "67eee66d9675859abc45aeedd08406eae28ae8541f8b1af63950cc3cab1c047e",
        "8429c82aa06e52df18c48f0807a5aa025859eab8c46bc88e7ca3e5533803da81",
        "a326e535e4d7616c2426634aa40ce1d54d285f4c999e9b283e8af3e1667ad030",
        "6dd8b1dc08529081e02d649d2fd8129347e309f804257fa08cd40a1ac1e5bdbb",
        "ecf566049d9c826102826aa2c881ae73de6ffe35d0bc6b891f479170f37a610b",
    ]

    /// Whether this is an earlier version's welcome note, exactly as it was written.
    public static func isEarlierVersion(_ text: String) -> Bool {
        let digest = SHA256.hash(data: Data(text.utf8))
        return earlier.contains(digest.map { String(format: "%02x", $0) }.joined())
    }
}

extension NotesStore {
    /// Replaces an earlier version's welcome note with this version's, unless you changed it. Returns how many were replaced.
    @discardableResult
    public func refreshWelcomeNote() -> Int {
        let outdated = library.notes.filter { !$0.isEncrypted && WelcomeNote.isEarlierVersion($0.text) }
        for note in outdated {
            updateNote(note.id, touch: false) { $0.text = WelcomeNote.text }
        }
        return outdated.count
    }

    /// The welcome note as this version writes it, if the library has one outside the Trash.
    public var welcomeNoteID: UUID? {
        library.notes.first { !$0.isTrashed && !$0.isEncrypted && $0.text == WelcomeNote.text }?.id
    }
}
