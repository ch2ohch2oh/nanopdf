import AppKit

@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            return item
        }

        _ = menu("NanoPDF", [
            item("About NanoPDF", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            item("Check for Updates…", #selector(AppDelegate.checkForUpdates(_:))),
            .separator(),
            item("Hide NanoPDF", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit NanoPDF", #selector(NSApplication.terminate(_:)), "q"),
        ])

        let pinned = item("Pinned", nil)
        pinned.submenu = NSMenu(title: "Pinned")
        pinned.submenu?.delegate = PinnedMenu.shared

        // AppKit adds Open Recent by itself, right after Open, so Pinned ends up just below it.
        _ = menu("File", [
            item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"),
            pinned,
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Save", #selector(NSDocument.save(_:)), "s"),
            item("Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift]),
            item("Discard My Changes…", #selector(PDFFileDocument.discardChanges(_:))),
            .separator(),
            item("PDF Info", #selector(ReaderWindowController.showInfo(_:)), "i"),
            item("Print…", #selector(NSDocument.printDocument(_:)), "p"),
        ])

        _ = menu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find…", #selector(ReaderWindowController.showSearch(_:)), "f"),
            item("Find Next", #selector(ReaderWindowController.findNext(_:)), "g"),
            item("Find Previous", #selector(ReaderWindowController.findPrevious(_:)), "g", [.command, .shift]),
        ])

        _ = menu("View", [
            item("Show Sidebar", #selector(ReaderWindowController.toggleContents(_:)), "s", [.command, .option]),
            item("Contents", #selector(ReaderWindowController.showContents(_:)), "1", [.command, .option]),
            item("Pages", #selector(ReaderWindowController.showPages(_:)), "2", [.command, .option]),
            item("Notes", #selector(ReaderWindowController.showNotes(_:)), "3", [.command, .option]),
            .separator(),
            item("Zoom In", #selector(ReaderWindowController.zoomIn(_:)), "+"),
            item("Zoom Out", #selector(ReaderWindowController.zoomOut(_:)), "-"),
            item("Actual Size", #selector(ReaderWindowController.actualSize(_:)), "1"),
            item("Comfortable Size", #selector(ReaderWindowController.comfortableSize(_:)), "0"),
            item("Fit to Width", #selector(ReaderWindowController.fitWidth(_:)), "9"),
            item("Fit Whole Page", #selector(ReaderWindowController.fitPage(_:)), "8"),
            .separator(),
            item("Two Pages", #selector(ReaderWindowController.toggleTwoPages(_:)), "2"),
            item("Rotate Left", #selector(ReaderWindowController.rotateLeft(_:)), "l"),
            item("Rotate Right", #selector(ReaderWindowController.rotateRight(_:)), "r"),
            item("Dark Pages", #selector(ReaderWindowController.toggleNight(_:)), "n", [.command, .shift]),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])

        _ = menu("Annotate", [
            item("Highlight", #selector(ReaderWindowController.highlightText(_:)), "h", [.command, .control]),
            item("Underline", #selector(ReaderWindowController.underlineText(_:)), "u", [.command, .control]),
            item("Strikethrough", #selector(ReaderWindowController.strikeText(_:)), "s", [.command, .control]),
            item("Comment", #selector(ReaderWindowController.commentOnText(_:)), "m", [.command, .control]),
            item("Add Note to Page", #selector(ReaderWindowController.addNote(_:)), "n", [.command, .control]),
            .separator(),
            item("Copy All Notes", #selector(ReaderWindowController.copyAllNotes(_:))),
        ])

        _ = menu("Go", [
            item("Back", #selector(ReaderWindowController.goBackInHistory(_:)), "["),
            item("Forward", #selector(ReaderWindowController.goForwardInHistory(_:)), "]"),
            .separator(),
            item("Previous Page", #selector(ReaderWindowController.previousPage(_:)), "\u{F700}", [.command, .option]),
            item("Next Page", #selector(ReaderWindowController.nextPage(_:)), "\u{F701}", [.command, .option]),
            item("Go to Page…", #selector(ReaderWindowController.goToPage(_:)), "g", [.command, .option]),
        ])

        NSApp.windowsMenu = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        return main
    }
}
