import AppKit
import MDPreviewCore
import UniformTypeIdentifiers
import WebKit

// MARK: - Printing and export

/// Print… and Export as PDF: the print settings, the job's title, the save panel and WebKit's print
/// operation. Its state (`printCompletion`) is stored in `DocumentWindowController.swift`, since an
/// extension cannot hold stored properties.
extension DocumentWindowController {
    /// The print settings for printing this document, with macOS's standard page header and footer
    /// turned off (`NSPrintHeaderAndFooter`, `NSPrintInfo.h`: whether `-[NSView pageHeader]` and
    /// `pageFooter` are drawn). They are the document's own settings, which Page Setup and the print
    /// panel change and keep; a window without a document (in tests) gets a copy of the app-wide
    /// settings, which stay unchanged.
    ///
    /// The header and footer are documented as drawn outside the margins, but WebKit's print view
    /// sets the margins itself (to the `@page` margins in `base.css`), and AppKit draws them about
    /// 15 points from the paper's top and bottom edges whatever the margins. Given margins of its
    /// own, the print view lays the page out smaller and scales it up, so its first lines rise into
    /// that band and over the header; and the band can lie outside a printer's printable area. No
    /// documented setting places them clear of the page on every printer, so the app asks for none,
    /// explicitly, so a header and footer turned on in the user's defaults are not drawn either.
    func makePrintInfo() -> NSPrintInfo {
        let info = (document as? NSDocument)?.printInfo
            ?? (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = false
        return info
    }

    /// The print job's title, which the print panel and the print queue show: the file's name
    /// without its extension. It comes from a
    /// file name, so its control and bidirectional characters are taken out (`ControlCharacters.neutralised`),
    /// those that separate words becoming a space. It is only ever handed over as plain text (the
    /// job title), never read as markup or a format string. A name with nothing left is "Untitled".
    static func printTitle(for url: URL) -> String {
        let title = ControlCharacters.neutralised(url.deletingPathExtension().lastPathComponent)
        return title.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled" : title
    }

    @objc func printDocument(_ sender: Any?) {
        runPrintOperation(with: makePrintInfo(), showPanels: true)
    }

    /// Asks where to save, then prints the page to that PDF file.
    @objc func exportAsPDF(_ sender: Any?) {
        guard let window else { return }
        let panel = makeExportPanel()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.exportPDF(to: url) }
        }
    }

    /// The save panel for Export as PDF, not yet shown: it starts in the document's folder, named
    /// after the document. If that folder is not there any more (moved or deleted while the document
    /// is open), the panel starts where the system would start it.
    func makeExportPanel() -> NSSavePanel {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = session.url.deletingPathExtension().lastPathComponent + ".pdf"
        panel.canCreateDirectories = true
        let folder = session.url.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        if session.url.isFileURL, FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder),
           isFolder.boolValue
        {
            panel.directoryURL = folder
        }
        return panel
    }

    /// Prints the page to a PDF file at `url`, as a sheet on the window, with no panels.
    func exportPDF(to url: URL, completion: ((Bool) -> Void)? = nil) {
        // A copy, so saving to a file is not kept in the document's settings for the next print.
        let info = (makePrintInfo().copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        runPrintOperation(with: info, showPanels: false, completion: completion)
    }

    /// WebKit's print operation for the page, titled with the document (`printTitle(for:)`), with
    /// or without panels. Making it prints nothing.
    func makePrintOperation(with info: NSPrintInfo, showPanels: Bool) -> NSPrintOperation {
        let operation = page.webView.printOperation(with: info)
        operation.showsPrintPanel = showPanels
        operation.showsProgressPanel = showPanels
        operation.jobTitle = Self.printTitle(for: session.url)
        return operation
    }

    /// WebKit's operation must run modally for the window (not `run()`), so the page can be drawn
    /// while it waits.
    ///
    /// A magnified page is put back to normal size before it prints, and left there
    /// (`prepareForPrinting()`). WebKit prints the page at its magnification (its scale is a
    /// transform on the whole page, which printing keeps, unlike the page zoom), and a magnified
    /// page came out blank (but for the header and footer, which were asked for then). The change reaches the web content
    /// process before the print operation's own requests, which follow it on the same connection.
    private func runPrintOperation(with info: NSPrintInfo, showPanels: Bool, completion: ((Bool) -> Void)? = nil) {
        guard let window, printCompletion == nil else {
            completion?(false)
            return
        }
        prepareForPrinting()
        let operation = makePrintOperation(with: info, showPanels: showPanels)
        printCompletion = completion ?? { _ in }
        operation.runModal(for: window, delegate: self,
                           didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
    }

    /// AppKit calls this on the thread the operation finished on, which is a background thread when
    /// WebKit's operation runs without panels.
    @objc private nonisolated func printOperationDidRun(_ operation: NSPrintOperation, success: Bool,
                                                        contextInfo: UnsafeMutableRawPointer?)
    {
        Task { @MainActor in self.printFinished(success: success) }
    }

    private func printFinished(success: Bool) {
        finishPrinting()
        let completion = printCompletion
        printCompletion = nil
        completion?(success)
    }

    /// Before printing: a magnified page goes to normal size and stays there (giving the
    /// magnification back would mean putting back a place worked out before printing, over any edit
    /// or theme change made while the panel was up). The page then reports its place as after any
    /// scroll. No pinch or smart zoom may magnify it again while it prints: Export as PDF shows no
    /// sheet, so the window still takes gestures.
    func prepareForPrinting() {
        page.webView.allowsMagnification = false
        if page.webView.magnification != 1 { page.webView.magnification = 1 }
    }

    /// After printing, whether it was done, failed or cancelled: pinch and smart zoom again.
    func finishPrinting() {
        page.webView.allowsMagnification = true
    }
}
