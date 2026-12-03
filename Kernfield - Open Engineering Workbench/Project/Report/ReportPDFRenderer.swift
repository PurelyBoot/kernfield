//
//  ReportPDFRenderer.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import CoreGraphics
import Foundation

/// Lays out a ReportDocument on A4 pages with CoreGraphics: title page, table
/// of contents with page numbers, flowing sections (tables split across pages
/// with repeated headers), charts, footers "Page x of y" and PDF bookmarks.
enum ReportPDFRenderer {
    enum RenderError: LocalizedError {
        case cannotCreatePDF
        var errorDescription: String? { L("The PDF file could not be created.") }
    }

    static let pageSize = CGSize(width: 595.28, height: 841.89)
    static let margin: CGFloat = 50
    static let contentTop: CGFloat = 64
    static let contentBottom: CGFloat = 841.89 - 64
    static var contentWidth: CGFloat { pageSize.width - 2 * margin }

    static let ink = NSColor(calibratedWhite: 0.10, alpha: 1)
    static let muted = NSColor(calibratedWhite: 0.42, alpha: 1)
    static let rule = NSColor(calibratedWhite: 0.82, alpha: 1)
    static let accent = NSColor(calibratedRed: 0.09, green: 0.16, blue: 0.24, alpha: 1)
    static let palette: [NSColor] = [
        NSColor(calibratedRed: 0.15, green: 0.39, blue: 0.92, alpha: 1),
        NSColor(calibratedRed: 0.92, green: 0.35, blue: 0.05, alpha: 1),
        NSColor(calibratedRed: 0.09, green: 0.64, blue: 0.29, alpha: 1),
        NSColor(calibratedRed: 0.86, green: 0.15, blue: 0.15, alpha: 1),
        NSColor(calibratedRed: 0.49, green: 0.23, blue: 0.93, alpha: 1),
        NSColor(calibratedRed: 0.05, green: 0.58, blue: 0.53, alpha: 1),
    ]

    typealias DrawOperation = (CGContext) -> Void

    /// The result of the layout pass.
    struct Layout {
        var pages: [[DrawOperation]]
        /// Section title → 0-based index into the content pages.
        var sectionPages: [(title: String, page: Int)]
    }

    // MARK: - Public entry

    /// Writes the PDF. Returns the total page count.
    @discardableResult
    static func write(_ document: ReportDocument, to url: URL) throws -> Int {
        let appended = document.appendedPDFs.compactMap { item -> (String, CGPDFDocument)? in
            guard let pdf = CGPDFDocument(item.url as CFURL), pdf.numberOfPages > 0 else { return nil }
            return (item.title, pdf)
        }
        let layout = layoutSections(document.sections)
        let tocEntries = layout.sectionPages.count + appended.count
        let tocPages = max(1, Int(ceil(Double(tocEntries) / Double(tocLinesPerPage))))
        let firstContentPage = 1 + tocPages
        let appendedPageCount = appended.reduce(0) { $0 + $1.1.numberOfPages }
        let totalPages = firstContentPage + layout.pages.count + appendedPageCount

        var toc: [(String, Int)] = layout.sectionPages.map { ($0.title, firstContentPage + $0.page + 1) }
        var nextAppended = firstContentPage + layout.pages.count + 1
        for (title, pdf) in appended {
            toc.append((title, nextAppended))
            nextAppended += pdf.numberOfPages
        }

        var mediaBox = CGRect(origin: .zero, size: pageSize)
        var info: [CFString: Any] = [
            kCGPDFContextTitle: "\(document.title.projectName) · \(document.title.subtitle)",
            kCGPDFContextCreator: "Kernfield",
        ]
        if !document.title.author.isEmpty { info[kCGPDFContextAuthor] = document.title.author }
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, info as CFDictionary) else {
            throw RenderError.cannotCreatePDF
        }
        let footerLeft = [document.title.projectName, document.title.team].filter { !$0.isEmpty }.joined(separator: " · ")

        page(context) { drawTitlePage(document.title) }
        for tocPage in 0..<tocPages {
            page(context) {
                drawTOC(Array(toc.dropFirst(tocPage * tocLinesPerPage).prefix(tocLinesPerPage)), first: tocPage == 0)
                drawFooter(left: footerLeft, page: 2 + tocPage, total: totalPages)
            }
        }
        for (index, operations) in layout.pages.enumerated() {
            page(context) {
                operations.forEach { $0(context) }
                drawFooter(left: footerLeft, page: firstContentPage + index + 1, total: totalPages)
            }
        }
        // Appended reports (e.g. Formula Student), scaled onto A4 in the same pass.
        for (_, pdf) in appended {
            for number in 1...pdf.numberOfPages {
                guard let source = pdf.page(at: number) else { continue }
                context.beginPDFPage(nil)
                let target = CGRect(origin: .zero, size: pageSize)
                context.concatenate(source.getDrawingTransform(.mediaBox, rect: target, rotate: 0, preserveAspectRatio: true))
                context.drawPDFPage(source)
                context.endPDFPage()
            }
        }
        // Bookmarks: PDFKit does not persist an outline it adds, CoreGraphics does.
        let children: [[String: Any]] = [[kCGPDFOutlineTitle as String: L("Contents"), kCGPDFOutlineDestination as String: 2]]
            + toc.map { [kCGPDFOutlineTitle as String: $0.0, kCGPDFOutlineDestination as String: $0.1] }
        CGPDFContextSetOutline(context, [kCGPDFOutlineChildren as String: children] as CFDictionary)
        context.closePDF()
        return totalPages
    }

    static let tocLinesPerPage = 34

    // MARK: - Page plumbing

    /// Runs `draw` on a new page in a top-left, y-down coordinate system.
    private static func page(_ context: CGContext, _ draw: () -> Void) {
        context.beginPDFPage(nil)
        context.saveGState()
        context.translateBy(x: 0, y: pageSize.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
        context.endPDFPage()
    }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func attributed(_ text: String, size: CGFloat = 9.5, weight: NSFont.Weight = .regular, color: NSColor = ink,
                           alignment: NSTextAlignment = .left) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = alignment
        paragraph.lineSpacing = 1.5
        return NSAttributedString(string: text, attributes: [.font: font(size, weight), .foregroundColor: color, .paragraphStyle: paragraph])
    }

    static func height(of text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                               options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    static func draw(_ text: NSAttributedString, in rect: CGRect) {
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    // MARK: - Title, contents, footer

    private static func drawTitlePage(_ title: ReportDocument.TitlePage) {
        accent.setFill()
        CGRect(x: 0, y: 0, width: pageSize.width, height: 230).fill()
        if let data = title.logoPNG, let logo = NSImage(data: data), logo.size.width > 0 {
            let maxSide: CGFloat = 110
            let scale = min(maxSide / logo.size.width, maxSide / logo.size.height)
            let size = CGSize(width: logo.size.width * scale, height: logo.size.height * scale)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: CGRect(x: pageSize.width - margin - size.width - 10, y: 50, width: size.width + 20, height: size.height + 20),
                         xRadius: 10, yRadius: 10).fill()
            logo.draw(in: CGRect(x: pageSize.width - margin - size.width, y: 60, width: size.width, height: size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        draw(attributed(title.subtitle.uppercased(), size: 10, weight: .semibold, color: NSColor(calibratedWhite: 0.85, alpha: 1)),
             in: CGRect(x: margin, y: 70, width: 330, height: 20))
        let name = attributed(title.projectName, size: 28, weight: .bold, color: .white)
        draw(name, in: CGRect(x: margin, y: 96, width: 330, height: 110))

        var y: CGFloat = 280
        let rows: [(String, String)] = [
            (L("Date"), title.date.formatted(date: .long, time: .shortened)),
            (L("Author"), title.author),
            (L("Team"), title.team),
            (L("Modules"), title.modules.joined(separator: ", ")),
        ].filter { !$0.1.isEmpty }
        for (label, value) in rows {
            draw(attributed(label, size: 10, weight: .semibold, color: muted), in: CGRect(x: margin, y: y, width: 120, height: 20))
            let text = attributed(value, size: 12)
            let h = height(of: text, width: contentWidth - 130)
            draw(text, in: CGRect(x: margin + 130, y: y - 1, width: contentWidth - 130, height: h + 4))
            y += max(26, h + 12)
        }
        draw(attributed(L("Created with Kernfield · Open Engineering Workbench. Results are engineering estimates; see the validation chapter for what has been checked."),
                        size: 8.5, color: muted),
             in: CGRect(x: margin, y: pageSize.height - 90, width: contentWidth, height: 40))
    }

    private static func drawTOC(_ entries: [(String, Int)], first: Bool) {
        var y = contentTop
        if first {
            draw(attributed(L("Contents"), size: 20, weight: .bold), in: CGRect(x: margin, y: y, width: contentWidth, height: 30))
            y += 44
        }
        for (index, entry) in entries.enumerated() {
            let number = attributed("\(entry.1)", size: 11, alignment: .right)
            let label = attributed(entry.0, size: 11)
            draw(label, in: CGRect(x: margin, y: y, width: contentWidth - 60, height: 18))
            draw(number, in: CGRect(x: pageSize.width - margin - 50, y: y, width: 50, height: 18))
            if index < entries.count {
                rule.setStroke()
                let path = NSBezierPath()
                path.setLineDash([1, 3], count: 2, phase: 0)
                let labelWidth = min(label.size().width, contentWidth - 80)
                path.move(to: CGPoint(x: margin + labelWidth + 6, y: y + 13))
                path.line(to: CGPoint(x: pageSize.width - margin - 50 + (50 - number.size().width) - 6, y: y + 13))
                path.stroke()
            }
            y += 20
        }
    }

    private static func drawFooter(left: String, page: Int, total: Int) {
        rule.setStroke()
        let line = NSBezierPath()
        line.move(to: CGPoint(x: margin, y: pageSize.height - 44))
        line.line(to: CGPoint(x: pageSize.width - margin, y: pageSize.height - 44))
        line.lineWidth = 0.5
        line.stroke()
        draw(attributed(left, size: 8, color: muted), in: CGRect(x: margin, y: pageSize.height - 38, width: contentWidth - 100, height: 14))
        draw(attributed(String(format: L("Page %d of %d"), page, total), size: 8, color: muted, alignment: .right),
             in: CGRect(x: pageSize.width - margin - 120, y: pageSize.height - 38, width: 120, height: 14))
    }

    // MARK: - Layout

    static func layoutSections(_ sections: [ReportSection]) -> Layout {
        var pages: [[DrawOperation]] = [[]]
        var y = contentTop
        var sectionPages: [(String, Int)] = []

        func newPage() {
            pages.append([])
            y = contentTop
        }
        func ensure(_ height: CGFloat) {
            if y + height > contentBottom, y > contentTop + 1 { newPage() }
        }
        func add(_ operation: @escaping DrawOperation) {
            pages[pages.count - 1].append(operation)
        }
        // Tables manage `y` themselves; this only opens a page.
        func appendPage() { pages.append([]) }

        for section in sections {
            if section.startsNewPage, !(pages.last?.isEmpty ?? true) { newPage() }
            ensure(80)
            sectionPages.append((section.title, pages.count - 1))
            let title = attributed(section.title, size: 18, weight: .bold, color: accent)
            let titleY = y
            add { _ in
                draw(title, in: CGRect(x: margin, y: titleY, width: contentWidth, height: 28))
                accent.setFill()
                CGRect(x: margin, y: titleY + 28, width: 40, height: 2.5).fill()
            }
            y += 42

            for block in section.blocks {
                switch block {
                case .heading(let text):
                    let heading = attributed(text, size: 12.5, weight: .semibold)
                    let h = height(of: heading, width: contentWidth)
                    y += 8
                    ensure(h + 60)  // keep with what follows
                    let top = y
                    add { _ in draw(heading, in: CGRect(x: margin, y: top, width: contentWidth, height: h + 2)) }
                    y += h + 6

                case .paragraph(let text, let muted):
                    for chunk in text.components(separatedBy: "\n") where !chunk.trimmingCharacters(in: .whitespaces).isEmpty {
                        let paragraph = attributed(chunk, size: muted ? 8.5 : 9.5, color: muted ? Self.muted : ink)
                        let h = min(height(of: paragraph, width: contentWidth), contentBottom - contentTop)
                        ensure(h)
                        let top = y
                        add { _ in draw(paragraph, in: CGRect(x: margin, y: top, width: contentWidth, height: h + 2)) }
                        y += h + 5
                    }
                    y += 3

                case .keyValues(let pairs):
                    let table = ReportTable(header: [], rows: pairs.map { [$0.0, $0.1] }, widths: [0.38, 0.62])
                    y = layoutTable(table, top: y, add: add, appendPage: appendPage)

                case .table(let table):
                    y = layoutTable(table, top: y, add: add, appendPage: appendPage)

                case .image(let data, let caption, let maxHeight):
                    guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { continue }
                    let scale = min(contentWidth / image.size.width, CGFloat(maxHeight) / image.size.height, 2)
                    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    let captionText = attributed(caption, size: 8, color: muted)
                    let captionHeight = caption.isEmpty ? 0 : height(of: captionText, width: contentWidth)
                    ensure(size.height + captionHeight + 10)
                    let top = y
                    add { _ in
                        let rect = CGRect(x: margin + (contentWidth - size.width) / 2, y: top, width: size.width, height: size.height)
                        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                        rule.setStroke()
                        NSBezierPath(rect: rect).stroke()
                        if !caption.isEmpty {
                            draw(captionText, in: CGRect(x: margin, y: top + size.height + 3, width: contentWidth, height: captionHeight + 2))
                        }
                    }
                    y += size.height + captionHeight + 14

                case .chart(let chart):
                    let height: CGFloat = 230
                    ensure(height + 10)
                    let top = y
                    add { context in drawChart(chart, in: CGRect(x: margin, y: top, width: contentWidth, height: height), context: context) }
                    y += height + 14

                case .verdict(let text, let passed):
                    let body = attributed(text, size: 9.5, weight: .medium)
                    let h = height(of: body, width: contentWidth - 22) + 14
                    ensure(h)
                    let top = y
                    let color = passed == nil ? palette[0] : (passed! ? palette[2] : palette[3])
                    add { _ in
                        color.withAlphaComponent(0.08).setFill()
                        CGRect(x: margin, y: top, width: contentWidth, height: h).fill()
                        color.setFill()
                        CGRect(x: margin, y: top, width: 4, height: h).fill()
                        draw(body, in: CGRect(x: margin + 14, y: top + 7, width: contentWidth - 22, height: h))
                    }
                    y += h + 10
                }
            }
            y += 10
        }
        if pages.last?.isEmpty == true, pages.count > 1 { pages.removeLast() }
        return Layout(pages: pages, sectionPages: sectionPages)
    }

    /// Places a table from `top`; returns the y below it.
    private static func layoutTable(_ table: ReportTable, top: CGFloat,
                                    add: (@escaping DrawOperation) -> Void, appendPage: () -> Void) -> CGFloat {
        var y = top
        let columns = max(table.header.count, table.rows.map(\.count).max() ?? 0)
        guard columns > 0 else { return y }
        let weights = table.widths.count == columns ? table.widths : Array(repeating: 1.0 / Double(columns), count: columns)
        let total = weights.reduce(0, +)
        let widths = weights.map { CGFloat($0 / total) * contentWidth }
        let padding: CGFloat = 4

        func cells(_ row: [String], bold: Bool) -> [NSAttributedString] {
            (0..<columns).map { index in
                attributed(index < row.count ? row[index] : "", size: 8.5, weight: bold ? .semibold : .regular, color: bold ? muted : ink)
            }
        }
        func rowHeight(_ texts: [NSAttributedString]) -> CGFloat {
            texts.enumerated().map { height(of: $1, width: widths[$0] - 2 * padding) }.max().map { $0 + 2 * padding } ?? 14
        }
        func place(_ texts: [NSAttributedString], at top: CGFloat, height h: CGFloat, fill: NSColor?) {
            add { _ in
                if let fill {
                    fill.setFill()
                    CGRect(x: margin, y: top, width: contentWidth, height: h).fill()
                }
                var x = margin
                for (index, text) in texts.enumerated() {
                    draw(text, in: CGRect(x: x + padding, y: top + padding, width: widths[index] - 2 * padding, height: h))
                    x += widths[index]
                }
                rule.setStroke()
                let line = NSBezierPath()
                line.move(to: CGPoint(x: margin, y: top + h))
                line.line(to: CGPoint(x: margin + contentWidth, y: top + h))
                line.lineWidth = 0.4
                line.stroke()
            }
        }

        let header = table.header.isEmpty ? nil : cells(table.header, bold: true)
        let headerHeight = header.map(rowHeight) ?? 0
        let firstRowHeight = table.rows.first.map { rowHeight(cells($0, bold: false)) } ?? 0
        if y + headerHeight + firstRowHeight > contentBottom, y > contentTop + 1 {
            appendPage()
            y = contentTop
        }
        if let header {
            place(header, at: y, height: headerHeight, fill: NSColor(calibratedWhite: 0.95, alpha: 1))
            y += headerHeight
        }
        for (index, row) in table.rows.enumerated() {
            let texts = cells(row, bold: false)
            let h = min(rowHeight(texts), contentBottom - contentTop - headerHeight)
            if y + h > contentBottom {
                appendPage()
                y = contentTop
                if let header {
                    place(header, at: y, height: headerHeight, fill: NSColor(calibratedWhite: 0.95, alpha: 1))
                    y += headerHeight
                }
            }
            var fill: NSColor? = index % 2 == 1 ? NSColor(calibratedWhite: 0.985, alpha: 1) : nil
            if index < table.rowStates.count, let state = table.rowStates[index] {
                fill = (state ? palette[2] : palette[3]).withAlphaComponent(0.09)
            }
            place(texts, at: y, height: h, fill: fill)
            y += h
        }
        return y + 10
    }

    // MARK: - Charts

    static func niceTicks(min low: Double, max high: Double, count: Int = 5) -> [Double] {
        guard high > low, low.isFinite, high.isFinite else { return [low] }
        let raw = (high - low) / Double(count)
        let magnitude = pow(10, floor(log10(raw)))
        let step = [1.0, 2, 2.5, 5, 10].map { $0 * magnitude }.first { $0 >= raw } ?? raw
        var ticks: [Double] = []
        let first = ceil(low / step)
        var index = 0.0
        while (first + index) * step <= high + step * 1e-9 {
            // Multiply instead of accumulating, and drop binary noise (0.6000000000000001).
            let value = Double(String(format: "%.12g", (first + index) * step)) ?? 0
            ticks.append(abs(value) < step * 1e-9 ? 0 : value)
            index += 1
        }
        return ticks
    }

    static func drawChart(_ chart: ReportChart, in frame: CGRect, context: CGContext) {
        let title = attributed(chart.title, size: 10, weight: .semibold)
        draw(title, in: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 16))
        let plot = CGRect(x: frame.minX + 48, y: frame.minY + 34, width: frame.width - 60, height: frame.height - 66)
        let series = chart.series.filter { !$0.points.isEmpty }
        let all = series.flatMap(\.points).filter { $0.x.isFinite && $0.y.isFinite }
        guard let minXRaw = all.map(\.x).min(), let maxXRaw = all.map(\.x).max() else {
            draw(attributed(L("No data."), size: 9, color: muted), in: plot)
            return
        }
        var minX = minXRaw
        var maxX = maxXRaw > minX ? maxXRaw : minX + 1
        // Point charts get room at the sides so edge markers are not cut.
        if series.contains(where: { $0.showsMarkers || !$0.drawsLine }) {
            let pad = (maxX - minX) * 0.05
            minX -= pad
            maxX += pad
        }
        let yValues = chart.clipsTransient
            ? series.flatMap { s in s.points.dropFirst(s.points.count / 2).map(\.y) }.filter(\.isFinite)
            : all.map(\.y)
        var minY = yValues.min() ?? 0, maxY = yValues.max() ?? 1
        if maxY - minY < 1e-12 { minY -= max(abs(minY) * 0.1, 0.5); maxY += max(abs(maxY) * 0.1, 0.5) }
        let pad = (maxY - minY) * (chart.clipsTransient ? 0.25 : 0.08)
        minY -= pad; maxY += pad

        func px(_ x: Double) -> CGFloat { plot.minX + CGFloat((x - minX) / (maxX - minX)) * plot.width }
        func py(_ y: Double) -> CGFloat {
            let t = (min(max(y, minY), maxY) - minY) / (maxY - minY)
            return chart.invertsY ? plot.minY + CGFloat(t) * plot.height : plot.maxY - CGFloat(t) * plot.height
        }

        for tick in niceTicks(min: minY, max: maxY) {
            let yy = py(tick)
            NSColor(calibratedWhite: 0.9, alpha: 1).setStroke()
            let line = NSBezierPath(); line.move(to: CGPoint(x: plot.minX, y: yy)); line.line(to: CGPoint(x: plot.maxX, y: yy)); line.lineWidth = 0.4; line.stroke()
            draw(attributed(tickLabel(tick), size: 7, color: muted, alignment: .right), in: CGRect(x: plot.minX - 46, y: yy - 5, width: 42, height: 10))
        }
        for tick in niceTicks(min: minX, max: maxX) {
            let xx = px(tick)
            draw(attributed(tickLabel(tick), size: 7, color: muted, alignment: .center), in: CGRect(x: xx - 30, y: plot.maxY + 3, width: 60, height: 10))
        }
        rule.setStroke()
        NSBezierPath(rect: plot).stroke()
        draw(attributed(chart.xLabel, size: 7.5, color: muted, alignment: .right), in: CGRect(x: plot.minX, y: plot.maxY + 14, width: plot.width, height: 12))
        draw(attributed(chart.yLabel, size: 7.5, color: muted), in: CGRect(x: frame.minX, y: frame.minY + 18, width: 200, height: 12))

        context.saveGState()
        context.clip(to: plot)
        for item in series {
            let color = palette[item.colorIndex % palette.count]
            let path = NSBezierPath()
            path.lineWidth = 1.2
            path.lineJoinStyle = .round
            for (index, point) in item.points.enumerated() where point.x.isFinite && point.y.isFinite {
                let p = CGPoint(x: px(point.x), y: py(point.y))
                if index == 0 || path.isEmpty { path.move(to: p) } else { path.line(to: p) }
            }
            color.setStroke()
            if item.drawsLine { path.stroke() }
            if item.showsMarkers || !item.drawsLine {
                color.setFill()
                for point in item.points where point.x.isFinite && point.y.isFinite {
                    NSBezierPath(ovalIn: CGRect(x: px(point.x) - 2.5, y: py(point.y) - 2.5, width: 5, height: 5)).fill()
                }
            }
        }
        context.restoreGState()

        // Legend right-aligned above the plot, clear of the data.
        let labels = series.filter { !$0.name.isEmpty }.map { ($0, attributed($0.name, size: 7.5)) }
        var legendX = plot.maxX - labels.reduce(0) { $0 + 20 + min($1.1.size().width, 110) }
        for (item, label) in labels {
            palette[item.colorIndex % palette.count].setFill()
            CGRect(x: legendX, y: frame.minY + 23, width: 10, height: 3).fill()
            draw(label, in: CGRect(x: legendX + 13, y: frame.minY + 19, width: 120, height: 12))
            legendX += 20 + min(label.size().width, 110)
        }
    }

    /// 0.31, 1.5, 1000, 500 000 — never "1e+03".
    static func tickLabel(_ value: Double) -> String {
        let magnitude = abs(value)
        if magnitude == 0 { return "0" }
        if magnitude >= 1000, magnitude < 1e9 { return Int(value.rounded()).formatted() }
        if magnitude < 1e-3 || magnitude >= 1e9 { return String(format: "%.2g", value) }
        return String(format: "%.3g", value)
    }
}
