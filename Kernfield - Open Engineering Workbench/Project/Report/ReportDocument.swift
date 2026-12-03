//
//  ReportDocument.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import Observation

/// Content of a PDF report, independent of layout: sections made of blocks.
/// Built on the main actor (ReportBuilder), laid out by ReportPDFRenderer.
struct ReportDocument {
    struct TitlePage {
        var projectName: String
        var subtitle: String
        var date: Date
        var author: String
        var team: String
        var modules: [String]
        var logoPNG: Data?
    }

    var title: TitlePage
    var sections: [ReportSection]
    /// PDF files whose pages are appended at the end (e.g. the Formula Student report).
    var appendedPDFs: [(title: String, url: URL)] = []
}

struct ReportSection {
    var title: String
    var blocks: [ReportBlock]
    /// Starts on a new page (chapters); subsections flow on.
    var startsNewPage = true
}

enum ReportBlock {
    case heading(String)
    case paragraph(String, muted: Bool = false)
    case keyValues([(String, String)])
    case table(ReportTable)
    case image(Data, caption: String, maxHeight: Double = 300)
    case chart(ReportChart)
    case verdict(String, passed: Bool?)
}

struct ReportTable {
    var header: [String]
    var rows: [[String]]
    /// Relative column widths; equal when empty.
    var widths: [Double] = []
    /// Per row: nil = neutral, true = pass (green), false = fail (red).
    var rowStates: [Bool?] = []
}

struct ReportChart {
    struct Series {
        var name: String
        var points: [(x: Double, y: Double)]
        /// 0 blue, 1 orange, 2 green, 3 red, 4 purple, …
        var colorIndex: Int
        var showsMarkers = false
        /// false: markers only (scatter plots).
        var drawsLine = true
    }

    var title: String
    var xLabel: String
    var yLabel: String
    var series: [Series]
    /// Pressure coefficients are drawn with negative values up, as is customary.
    var invertsY = false
    /// Robust y range from the second half of each series (start-up transients).
    var clipsTransient = false
}

/// Which parts go into the report; kept per user in the defaults.
struct ReportOptions: Codable, Equatable {
    enum Section: String, Codable, CaseIterable, Identifiable {
        case geometry, cfd, studies, optimization, fem, thermal, topology, rocket, validation, timeline, formulaStudent

        var id: String { rawValue }
        var title: String {
            switch self {
            case .geometry: return L("Geometry")
            case .cfd: return "CFD"
            case .studies: return L("CFD studies")
            case .optimization: return L("Design optimization")
            case .fem: return "FEM"
            case .thermal: return L("Thermal")
            case .topology: return L("Topology optimization")
            case .rocket: return L("Rocket")
            case .validation: return L("Validation")
            case .timeline: return L("Timeline (appendix)")
            case .formulaStudent: return L("Formula Student report (appendix)")
            }
        }
    }

    enum Runs: String, Codable, CaseIterable, Identifiable {
        case current, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .current: return L("Current results only")
            case .all: return L("Current results and all recorded runs")
            }
        }
    }

    /// Stored as the excluded set, so sections added in later versions are on.
    var excludedSections: Set<Section> = []
    var sections: Set<Section> {
        get { Set(Section.allCases).subtracting(excludedSections) }
        set { excludedSections = Set(Section.allCases).subtracting(newValue) }
    }
    var runs: Runs = .all
    var author: String = NSFullUserName()
    var team: String = ""
    /// Absolute path to a PNG/JPEG logo for the title page.
    var logoPath: String = ""

    func includes(_ section: Section) -> Bool { sections.contains(section) }
}

@Observable
final class ReportSettings {
    static let shared = ReportSettings()
    private static let key = "Kernfield.report.options"
    private let defaults: UserDefaults

    var options: ReportOptions {
        didSet {
            if let data = try? JSONEncoder().encode(options) { defaults.set(data, forKey: Self.key) }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        options = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(ReportOptions.self, from: $0) } ?? ReportOptions()
    }
}
