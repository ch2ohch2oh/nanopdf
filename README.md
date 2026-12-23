# NanoPDF

A small, quiet PDF reader for the Mac.

**[Download for Mac](https://github.com/ch2ohch2oh/nanopdf/releases/latest/download/NanoPDF.zip)** · [Website](https://ch2ohch2oh.github.io/nanopdf/)

[![Highlighting a sentence, commenting on a phrase and adding a note in NanoPDF](docs/demo.gif)](https://ch2ohch2oh.github.io/nanopdf/)

## Install

You need macOS 15 or later. The download works on Apple silicon and Intel Macs, but has only been tested on Apple silicon.

1. [Download NanoPDF](https://github.com/ch2ohch2oh/nanopdf/releases/latest/download/NanoPDF.zip), unzip it and drag it to Applications.
2. Open it. macOS will say it can't verify the app, because it isn't notarized by Apple. Close the message.
3. Go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**.

You only need to do this once for each version.

## What it does

- **Recent PDFs:** switch between covers and a list with folder paths. Pin files to keep them at the top, even after clearing Open Recent, and open them from **File > Pinned** while you read.
- **Read:** contents, page thumbnails, search, two pages side by side, and dark pages. It reopens each file where you left off.
- **Mark up:** select text to highlight, underline, strike through or comment. Add a note anywhere on a page.
- **Fill in forms** and save your answers in the PDF.
- **Save when you say so:** your file changes only when you press Save, and **File > Discard My Changes** goes back to the last save. If a PDF is digitally signed, NanoPDF warns you first and offers to save a copy.

Highlights and notes are stored in the PDF itself as standard annotations. There is no account, and the app has no network code.

## Handy shortcuts

| Action | Keys |
|---|---|
| Search | ⌘F |
| Go to a page | ⌥⌘G |
| Go back after a jump or link | ⌘[ |
| Toggle sidebar | ⌥⌘S |
| Contents, pages or notes in the sidebar | ⌥⌘1, ⌥⌘2 or ⌥⌘3, then the arrow keys |
| PDF info | ⌘I |
| Highlight selected text | ⌃⌘H |
| Comment on selected text | ⌃⌘M |
| Add a note to the page | ⌃⌘N |
| Zoom in or out | ⌘+ or ⌘−, or ⌘ and scroll |
| Actual size | ⌘1 |
| Fit to width | ⌘9 |
| Two pages | ⌘2 |
| Rotate left or right | ⌘L or ⌘R |
| Dark pages | ⇧⌘N |

## Build it

You need macOS 15 or later and Xcode. Open `NanoPDF.xcodeproj` and press Run. The app uses only Apple's own frameworks, so there is nothing else to install.

## Release it

1. In the Xcode project, raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in both the Debug and Release settings.
2. Commit and push to `main`.
3. Push a matching tag, such as `git tag v1.0.2 && git push origin v1.0.2`.

GitHub Actions then runs the tests, builds the app and publishes the release. It stops if the tag doesn't match the app version.
