# Novrin Recall for Mac: first version

Finds documents and screenshots by words and by meaning, on this Mac alone. For somebody who is not technical: pick a folder, wait, ask.

Not in this version: answers written by an AI, a download of a better language model, reading mail, notes of other apps or browser history, OpenDocument and old Excel or PowerPoint files, a shortcut for the whole Mac, start at login, Windows and Linux.

## Safety rules

These come before every feature. When a rule and a feature disagree, the feature goes.

1. **Only folders the user picked are read.** Before a folder is picked nothing is read at all. The app never asks for Full Disk Access.
2. **Files are only read, never changed.** They are opened for reading only; not even the time of the last reading is set.
3. **Nothing leads outside.** Symbolic links and aliases are not followed. The app goes down to a file folder by folder, from the picked one, and follows no link on the way; so it cannot end up anywhere else. A folder that was replaced by another one (another disk with the same name) is not read until it is picked again.
4. **Some things are never read**, wherever they are:
   - hidden files and folders, and everything inside packages such as apps and photo libraries: those that macOS knows, and a list for others;
   - names that look like secrets: `.env`, key and certificate files, password lists and password safes, wallets, recovery codes (the whole list is in `Rules.swift`). A folder with such a name is left out as a whole;
   - text files that hold a private key, whatever their name;
   - mail, browser profiles, the `Library` folders and the folder of the app itself. A folder inside a profile cannot be picked either.
5. **Taking a folder out deletes everything about it**: names, text, word lists and vectors. The database is then written anew, so that no rest stays in free space. The text of a file that is deleted, renamed to a secret name, or changed is overwritten in the database, and the log beside it is emptied, at the latest when the app comes to rest. When deleting fails, it is tried again until it works, also after a restart. When only the writing anew fails, for example on a full disk, the window says so, and it is tried again every ten minutes. It needs about as much free space and memory as the index is large.
6. **No network.** The app has no code that uses it. It does not ask macOS to download language models either. Files that are only in iCloud are listed, not fetched.
7. **Files come from strangers.** They are taken apart in a helper process that macOS locks in (see "The reader"). It can reach neither the network nor the files of the user, and is ended when it takes too long or too much memory. One bad file never stops the rest.
8. **The index can always be made anew.** The files are the truth, the index is a copy. A damaged index is thrown away and made again from the list of folders.
9. **Honest results.** Every result says whether it was found by the same words or by similar meaning. The app says how well search by meaning works in the languages it found.

**Not encrypted**: the index holds the text of the user's documents. It is protected by the user's account and by FileVault if that is on, by nothing else. The app says so before the first folder is picked, and in the settings.

## What is read

| Kind | Files | How |
|---|---|---|
| PDF | `pdf` | the text of each page; pages without text are read as pictures |
| Text | `txt text log csv tsv md markdown` | UTF-8, UTF-16, else Western letters |
| Documents | `rtf doc docx docm` | Word's own text, with tables, notes, headers and comments |
| Tables | `xlsx xlsm` | every sheet: words and numbers as they are saved |
| Slides | `pptx pptm` | every slide with its notes |
| Web pages | `html htm xhtml webarchive` | the words, without scripts; nothing is loaded |
| Pictures | `png jpg jpeg heic heif tiff tif gif bmp webp` | Apple's text recognition, on this Mac |

Limits for each file: 200 MB (texts and web pages 30 MB), 3,000 pages, 150 pages read as pictures, 2 million characters of text, 400 MB unpacked and 5,000 parts for Office files, pictures of up to 200 million pixels (read at 4,000 pixels at most). What is beyond is left out, and the file is listed as read in part.

**Names count too.** A file whose text cannot be read can still be found by its name.

## The reader

The app starts itself a second time as a helper with `--reader`, inside a macOS sandbox (`sandbox-exec`):

- no network, no writing, no starting of programs;
- no reading of anything in `/Users`, `/Volumes`, `/Applications`, temporary folders or the settings of the Mac. What belongs to macOS itself can be read. The app opens the file and hands over its contents through a pipe;
- no reading or changing of settings, no keychain, no messages to other programs that macOS lets one forbid here. This is a list of what is forbidden, not of what is allowed: Apple's text recognition needs too many parts of macOS for that.
- The answer comes back page by page. The app believes nothing in it: sizes are limited, text is only treated as text, and a preview comes as bare dots, so that the app never takes apart a picture itself.
- 60 seconds without a sign of life, 10 minutes in all, or more than 2 GB of memory end it. A file that ends the reader twice is listed and not tried again until it changes.

Text recognition needs models that macOS prepares once for each app, in `~/Library/Caches`. That takes a minute or two; the other files are read meanwhile. Only for this, the helper is started with leave to write to that one folder, and it is given an invented picture, never a file of the user. macOS refuses now and then while it is busy; then it is tried again, for some minutes. Without `sandbox-exec` nothing is read; there is no second way.

In the packaged app the helper is a second program, `Contents/Helpers/NovrinRecallReader`, the same code. Started from `Contents/MacOS` it counts as an app, and then Apple's text recognition crashes inside the lock. When the helper does not work at all, the app says so and keeps the files waiting, instead of listing each as unreadable.

ZIP files are read by the app's own reader, which counts what really comes out and checks the checksum. XML with a document type or entities is refused.

## The index

`~/Library/Application Support/Novrin Recall/`, folders `0700`, files `0600`, left out of Time Machine:

```
folders.json          the picked folders: the only thing that cannot be made anew
settings.json
Index.noindex/        Spotlight leaves folders with this ending alone
  recall.sqlite       SQLite in WAL mode, `secure_delete` on
```

- `files`: folder, path, size, time of change, file number, state, reason when not read.
- `passages`: up to about 600 characters each, cut between sentences, with page, language and vector. One passage of each file is its name.
- `words`: full-text index (FTS5) without a copy of the text.

A file is replaced in one transaction: it is in the index as it was, or as it is. After a crash the app goes on where it stopped. The state "being read" is written first, so a file that takes the whole app down is noticed.

**Changes.** macOS tells the app which folders changed (FSEvents). These are listed again after a pause, and everything is compared at each start. A file with the same file number, size and time under another name was moved; its text is not read again. A file is only forgotten when its folder could be listed and it was not there. In a folder with more than a million files nothing is read any more, and the window says so. A folder that is away (unplugged disk) keeps its index.

**Calm.** A file that was read four times within ten minutes has to wait. One file at a time, with the lowest priority of macOS. It waits on battery and in Low Power Mode unless the user allows it, and when the Mac gets hot. A paused folder stays searchable but is neither listed nor read. Pictures come last, because they take longest.

**Text that was deleted leaves the disk.** SQLite overwrites what it deletes, the full-text index too. Once at rest the database is written anew and the log beside it emptied. That this is still to be done is noted in the index itself, so that a crash cannot make the app forget it.

**iCloud.** A file that was read and is now only in iCloud keeps its text, since it is still the user's file. It goes when the file is deleted or its folder taken out.

Local snapshots that macOS makes of the whole disk can hold deleted data for about a day. The app cannot change that, and says so in the README.

## Search

**Words.** Letters without accents and case; Chinese, Japanese and Korean in pairs of signs. A word also finds its longer forms (`rent` finds `rental`), and common endings are taken off. Text in quotation marks has to stand there exactly. Ranking is BM25.

**Meaning.** Nothing is downloaded; what macOS has was compared with the invented documents and questions in `Tests/RecallCoreTests/Bench`. The questions share no important word with the document that answers them.

| Method | English: right document first / in the first five |
|---|---|
| sentence model (`NLEmbedding.sentenceEmbedding`) | 21 % / 46 % |
| context model (`NLContextualEmbedding`), mean | 15 % / 56 % |
| the same, centred | 23 % / 67 % |
| word vectors (`NLEmbedding.wordEmbedding`), weighted by how rare a word is | **54 % / 79 %** |

- **English** uses word vectors, 300 numbers for each passage. In the question, rare words weigh more.
- **Other languages** have no word vectors in macOS. They use the context model, 512 numbers, centred: the average of invented sentences is taken off passages, that of invented questions off questions. Without this all texts look alike to it. The averages are kept in the index.
- When macOS brings another model, all vectors are worked out anew.
- Languages without either model are searched by words only, and the app says so.

**Together.** Both lists are joined by file. Words count by how rare they are and how much of the question a passage holds; a passage with all of them comes first. Meaning counts 0.7 of that, and at most 15 files are shown for their meaning alone. An English passage has to be near enough (0.53) to be shown at all.

**How good it is.** The documents and questions are invented, and are in `Tests/RecallCoreTests/Bench`. The weights were chosen with one set of questions; the numbers here come from another set that was not looked at for it. None of these questions shares an important word with the document that answers it. Right document first / in the first five:

| Language | Questions | Words only | Meaning only | Both, as in the app |
|---|---|---|---|---|
| English | 48 | 16 % / 33 % | 58 % / 89 % | **54 % / 87 %** |
| German | 20 | 15 % / 20 % | 50 % / 95 % | **55 % / 95 %** |
| French | 12 | 33 % / 33 % | 58 % / 91 % | **58 % / 75 %** |
| Spanish | 12 | 25 % / 33 % | 66 % / 91 % | **66 % / 83 %** |
| Japanese | 10 | 20 % / 20 % | 50 % / 90 % | **50 % / 90 %** |

- Questions that use words of the document: right document first in all cases, in every language. By meaning alone that is only 41 to 91 %, so words are needed too.
- English among 3,000 other invented documents: words only 18 % / 27 %, both 35 % / 56 %. With words of the document still 100 %.
- The sets are small. For French, Spanish and Japanese one question is 8 to 10 points.
- A question without an answer still gets the nearest files. The window calls them "Similar meaning" and says that they may not fit.
- The app calls English "good" and the languages of the context model "fair" in its settings.
- Meaning does not cross languages.

`swift test --filter findsWhatWasMeant` measures this again, and fails when it gets clearly worse.

**How quick it is.** 20,000 invented texts of 18 sentences, on an M1 Max that was busy with other work: read in 19 minutes, meanings worked out in 1 more. The first search takes 0.15 s, later ones 0.03 to 0.09 s, "more like this" 0.04 s. A new file is found after 2.5 s. The index is 54 MB; the measuring program used 70 MB of memory, without the helper. Large PDFs and pictures were not part of it and take longer. `RECALL_BIG=20000 swift test --filter BigTests` measures it again.

## Parts

| Target | What |
|---|---|
| `RecallCore` | everything without a window: `Rules`, `Walker`, `Extract…`, `ReaderHost`, `Store`, `Engine`, `Meaning`, `Finder` |
| `NovrinRecall` | the window, and the helper with `--reader` |

## Later

Better models as a download the user agrees to; OpenDocument, mail files and more kinds; a shortcut and a small search window; search across languages; saved searches; dates and people as filters; Windows and Linux.
