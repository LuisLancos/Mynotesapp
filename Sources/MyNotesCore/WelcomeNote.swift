import CryptoKit
import Foundation

/// The note that explains MyNotes: a new library starts with it, and Help shows it.
public enum WelcomeNote {
    public static let text = """
        Welcome to MyNotes

        Click the note icon in the menu bar, or press ⌃⌥N in any app, and start typing. The first line of a note is its title. Esc closes the panel, and the pin above the list keeps it open while you use other apps.

        ## Organise your notes

        - **Topics and groups** — the tag button above a note files it under as many topics and groups as you like. The + at the bottom left makes new ones.
        - **Colours** — the circle at the top right of a note gives it a colour label.
        - **Star and VIP** — the star marks a note, and the crown keeps it at the top of the list whatever the order.
        - **Order** — the ⇅ button sorts the list by date edited, date created or title, and groups it by date created, topic or group.
        - **Search** — ⌘F looks through titles, the text of your notes, their cards (title, address and comment) and topic names. Type several words to find notes that have all of them. The list shows the line that was found, and the words are marked in the note.
        - **Several at once** — ⌘-click or ⇧-click notes to delete, file, colour, star or export them together.

        ## Links, files and pictures inside a note

        - **Add one** — paste a link, a file, a folder's path or a picture with ⌘V, drop it on the note, or use **Add** above the text. It shows as a card right where you put it. ⌥⇧⌘V pastes as plain text instead.
        - **Emails** — drag an email from Mail into a note, or select it in Mail and choose **Add → Email Selected in Mail**. The card opens that email in Mail.
        - **Comment on it** — every card has a box for your comments, with as many lines as you like. ⌘↩ takes you back to the note.
        - **Move it** — drag the ≡ handle at the card's top right to another line. Backspace deletes a card, and ⌘Z brings it back.
        - **Resize a picture** — drag the round handle in its corner. Double-click the handle for the usual size.
        - **Website previews** — a link shows a small picture of its site. The gear menu turns this off.
        - **From your browser** — ⌃⌥B starts a note about the page open in your browser.

        ## Formatting

        Notes are Markdown. The buttons above the text add bold, italic, headings, lists, checklists, code and quotes, and the text is styled as you type. **Formatted** shows the note laid out for reading.

        ## Read and edit files

        Markdown, code, JSON, .env and other text files open inside this panel, where you can edit and save them. ⌘O opens a file, ⌘S saves it and ⌘W closes it. **External Files** in the sidebar lists the files that are open and the ones you opened lately. A text file attached to a note opens here too.

        ## Private and temporary notes

        - **Encrypt** — the padlock encrypts a note with your notes password. An encrypted note locks as soon as you move to another note or this panel closes, and asks for the password when you next open it. A locked note still shows its title, topics and groups; the gear menu can hide the titles. Deleting an encrypted note asks for the password too. The password is not stored anywhere, so a forgotten one cannot be recovered.
        - **Disappearing notes** — the hourglass makes a note vanish after an hour, a day, a week, a month, or on a date you pick.
        - **Trash** — a deleted note waits in the Trash for 30 days.

        ## Export and import

        The gear at the bottom left exports everything, or just the selected notes, as Markdown or JSON, and imports your notes from Mini Note. ⇧⌘S saves the open note as a file.

        ## Shortcuts

        - ⌃⌥N — new note, from any app
        - ⌃⌥B — new note about the page open in your browser
        - ⌃⌥M — show or hide this panel
        - ⌘N — new note
        - ⌘F — search your notes, or find in the file being shown
        - ⌘V — paste a link, file or picture as a card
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
