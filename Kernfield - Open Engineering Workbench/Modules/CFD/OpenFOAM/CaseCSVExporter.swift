//
//  CaseCSVExporter.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation
import UniformTypeIdentifiers

enum CaseCSVExporter {
    private static let forceCoeffsReader = ForceCoeffsReader()

    static func forceResultsCSV(
        for casePath: String,
        caseName: String,
        settings: SimulationSettings,
        boundingBox: STLBoundingBox?
    ) -> String? {
        let result = forceCoeffsReader.readLatest(
            from: casePath,
            settings: settings,
            boundingBox: boundingBox
        )

        guard case .success(let coefficients) = result else {
            return nil
        }

        var lines = ["case,cd,cl,drag_force_N,lift_force_N,source_file,time,reference_area_m2"]
        lines.append([
            caseName,
            String(coefficients.cd),
            String(coefficients.cl),
            String(coefficients.dragForce),
            String(coefficients.liftForce),
            coefficients.sourceFile,
            coefficients.timeDirectory,
            String(coefficients.referenceArea)
        ].joined(separator: ","))
        return lines.joined(separator: "\n")
    }

    @discardableResult
    static func exportForceCSV(
        casePath: String,
        caseName: String,
        settings: SimulationSettings,
        boundingBox: STLBoundingBox?,
        defaultDirectory: String? = nil,
        openAfterSave: Bool = false
    ) -> String {
        guard let csvContent = forceResultsCSV(
            for: casePath,
            caseName: caseName,
            settings: settings,
            boundingBox: boundingBox
        ) else {
            return L("No force results found to export.")
        }

        let fileName = "\(CaseNameUtility.sanitizedCaseName(caseName))_forces.csv"
        return exportContent(
            csvContent,
            suggestedName: fileName,
            defaultDirectory: defaultDirectory,
            openAfterSave: openAfterSave
        )
    }

    @discardableResult
    private static func exportContent(
        _ content: String,
        suggestedName: String,
        defaultDirectory: String?,
        openAfterSave: Bool
    ) -> String {
        let savePanel = NSSavePanel()
        savePanel.title = L("Export CSV")
        savePanel.nameFieldStringValue = suggestedName
        savePanel.canCreateDirectories = true
        savePanel.allowedContentTypes = [.commaSeparatedText]

        if let defaultDirectory, !defaultDirectory.isEmpty {
            savePanel.directoryURL = URL(fileURLWithPath: defaultDirectory)
        }

        guard savePanel.runModal() == .OK, let url = savePanel.url else {
            return L("CSV export cancelled.")
        }

        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            if openAfterSave {
                NSWorkspace.shared.open(url)
            }
            return L("CSV exported: \(url.path)")
        } catch {
            return L("CSV export failed: \(error.localizedDescription)")
        }
    }
}
