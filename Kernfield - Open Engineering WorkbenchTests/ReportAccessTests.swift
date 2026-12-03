//
//  ReportAccessTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class ReportAccessTests: XCTestCase {
    /// iOS shows only page one of a PDF in a frame; the phone page opens it in
    /// the system viewer instead (all pages, Share → Save to Files).
    func testPhonePageOpensPDFsOutsideAFrame() {
        let script = CompanionWebPage.script()
        XCTAssertTrue(script.contains("ext === \"pdf\""), "PDFs get their own branch")
        XCTAssertFalse(script.contains("[\"html\", \"pdf\"].includes(ext)"), "no PDF in an iframe")
    }

    /// ⌘K, the toolbar and File → Export Report… all open the PDF options.
    func testPaletteOpensThePDFReportOptions() throws {
        let model = WorkbenchModel()
        let command = try XCTUnwrap(CommandPaletteRegistry.commands(for: model).first { $0.id == "export.report" })
        XCTAssertEqual(command.shortcut, "⌥⌘E")
        ProjectReportPresenter.shared.isPresentingOptions = false
        command.perform()
        XCTAssertTrue(ProjectReportPresenter.shared.isPresentingOptions)
        ProjectReportPresenter.shared.isPresentingOptions = false
    }
}
