# Novrin Recall

Finds documents and screenshots on your Mac by their words and by what they mean. Pick a folder, wait a little, and ask.

- **Words and meaning together.** "The flat is freezing" finds the letter about broken radiators.
- **Reads** PDF, text, Markdown, RTF, Word, Excel, PowerPoint, saved web pages, and the words in pictures and screenshots.
- **Shows why.** Each result has the passage with the words marked, the page, and "Same words" or "Similar meaning".
- **Filters** by kind, folder and date, and "More Like This".
- **Stays up to date by itself** while it is open. It works in the background with little power and waits on battery, unless you allow it.
- **Says what it could not read**, and why.

It only finds. It writes no answers of its own.

## Your documents stay yours

- **Only the folders you pick are read.** Before you pick one, nothing is read. The app never asks for Full Disk Access.
- **Files are only read, never changed.**
- **No internet.** The app has no code that uses it. Everything happens on this Mac, with what macOS brings along.
- **Never read**: hidden files and folders, mail, browser data, and names that look like secrets, such as `.env`, key files, password lists and wallets. A secret inside a file with a harmless name cannot be noticed.
- **Take a folder out**, and everything the app knew about it is deleted. **Delete Everything** in Settings does it for all.

**The index is not encrypted by the app.** To search quickly, the app keeps the text of your documents in `~/Library/Application Support/Novrin Recall`. Only your user account can read it, and it is left out of Time Machine and Spotlight. Whoever can use your Mac account can read it. Turn on FileVault to protect it when the Mac is off.

macOS itself can keep a snapshot of the whole disk for about a day. Deleted text can still be in there until then.

## How well it finds

Measured with invented documents, and with questions that share no important word with the document that answers them. In the first five results:

| Language | Search by words only | Novrin Recall |
|---|---|---|
| English | 33 % | 87 % |
| German | 20 % | 95 % |
| French | 33 % | 75 % |
| Spanish | 33 % | 83 % |
| Japanese | 20 % | 90 % |

- These are small tests: 48 questions in English, 10 to 20 in the others. Among 3,000 other documents, English falls to 56 % (words only: 27 %).
- When the words of the question are in the document, it was always in the first five.
- **When there is no answer, the app still shows what is nearest.** Such results say "Similar meaning" and may not fit.
- Each language is searched by meaning on its own: an English question does not find a German text by meaning.
- In languages macOS has no model for, the app searches by words only, and says so in Settings.

How this was measured, and all rules, are in [docs/design.md](docs/design.md).

## Keys

| Key | Does |
|---|---|
| ⌘F | search |
| `"exact words"` | only files where this stands exactly so |
| ↓ ↑ or ⌘G ⇧⌘G | next, previous result |
| ⌘O | open the file |
| ⌘R | show it in Finder |
| ⌘L | more like this |
| ⇧⌘O | add a folder |
| ⌘1 ⌘2 ⌘, | search, folders, settings |

## Limits

- The first time takes a while: about a quarter of an hour for 20,000 short texts, longer for long PDFs and many pictures. You can search meanwhile.
- With a new version, macOS needs a minute or two to get its text recognition ready. Pictures come after that.
- Text recognition reads clear print well, handwriting often not.
- It works only while it is open. It does not start by itself when you log in.
- Files that are only in iCloud are not fetched. They are read once they are on this Mac. The folders iCloud Drive, Dropbox and similar that macOS keeps in the Library cannot be picked; Desktop and Documents can, also when iCloud keeps a copy of them.
- Not read: OpenDocument, old Excel and PowerPoint files, Pages, Numbers and Keynote, mail, and files with a password.
- A file that changes all the time, such as a log, is read again only every ten minutes or so.
- For each file there are limits, for example 200 MB and 3,000 pages. What is beyond is left out, and the file is listed.
- It has been tried on one Mac with Apple silicon, with invented documents only. It has not been tried on Intel, on other Macs, or with a server or iCloud folder, and the download is for Apple silicon only.

## Install

Needs macOS 14 or later and Apple silicon. The app is not signed with a paid Apple account, so macOS blocks it the first time. Try to open it once, then choose **Open Anyway** in System Settings, Privacy & Security. It does not become the standard app for any file.

## Build

- `macos/Sources/RecallCore`: folders, readers, index, search, without the window.
- `macos/Sources/NovrinRecall`: the app. It uses `novrin-kit`, which must be in the folder next to this one.

```bash
cd macos && swift test
```

```bash
macos/package.sh
```

The app and the disk image are then in `macos/dist`. The tests work only with invented documents in temporary folders.

For trying things out, in a debug build only. Without one of these settings a debug build does not start:

| Setting | Does |
|---|---|
| `NOVRIN_DATA=<folder>` | keeps the index and settings there |
| `NOVRIN_DEMO=1` | keeps everything in a temporary folder of its own, with invented documents |
| `NOVRIN_SNAPSHOT=<file.png>` | draws the window into a file and quits; `NOVRIN_SCENE` is `first`, `search`, `meaning`, `picture`, `none`, `table`, `like`, `folders`, `problem`, `settings` or `between`, `NOVRIN_SIZE` is `1200x740` or `smallest`, `NOVRIN_LOOK` is `light` or `dark` |
| `NOVRIN_SELFTEST=<empty folder>` | drives the app with invented documents through its field, buttons, menus and keys, kills a second one while it reads, and ends with code 0 when all was right. Real mouse clicks are not in it: macOS ignores made-up ones |
| `RECALL_BIG=20000 swift test --filter BigTests` | measures the speed with that many invented files |
