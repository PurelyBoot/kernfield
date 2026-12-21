//
//  OCCSTEPTessellator.swift
//  Kernfield - Open Engineering Workbench
//
//  Tessellates large STEP assemblies with OpenCASCADE's own mesher
//  (BRepMesh_IncrementalMesh) through DRAWEXE, which Homebrew installs
//  together with Gmsh. Measured on a 400 MB vehicle assembly (4 500 solids,
//  400 000 faces): Gmsh needs more than 12 minutes just to read it with part
//  labels, ~3 minutes without, and then crashed in its 2D mesher on damaged
//  faces; OCC reads and tessellates the same file in ~95 s and skips the
//  damaged faces instead of crashing.
//

import Foundation

enum OCCSTEPTessellator {
    /// DRAWEXE of the OpenCASCADE that Homebrew installs with Gmsh.
    static func drawExecutable(fileManager: FileManager = .default) -> URL? {
        var candidates = [
            "/opt/homebrew/opt/opencascade/bin/DRAWEXE",
            "/usr/local/opt/opencascade/bin/DRAWEXE",
            "/opt/homebrew/bin/DRAWEXE",
            "/usr/local/bin/DRAWEXE"
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path.split(separator: ":").map { "\($0)/DRAWEXE" }
        }
        return candidates.map(URL.init(fileURLWithPath:)).first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    /// Large assemblies go through OCC when it is installed; fusing bodies
    /// (a Gmsh boolean) and the CAD-face catalog (Gmsh topology) stay on Gmsh.
    static func shouldUse(forSTEPBytes bytes: Int64, options: STEPTessellationOptions, topologyRequested: Bool) -> Bool {
        bytes >= STEPImportLimits.largeAssemblyBytes && !options.fuseBodies && !topologyRequested
    }

    /// Linear and angular deflection for BRepMesh from Kernfield's quality
    /// options. BRepMesh controls the chord error instead of an edge length:
    /// a fifth of the target edge length, and the angle follows "elements per
    /// 2π". The import preview (OCC is only used for assemblies ≥ 100 MB, read
    /// in millimetres) uses 4 mm / 30°: 4.6 M triangles for a whole vehicle;
    /// a relative deflection gave more (5.4 M) for the same look.
    static func deflection(for options: STEPTessellationOptions) -> (linear: Double, angularDegrees: Double) {
        if options.relativeSizeDivisions != nil { return (4, 30) }
        let angular = 360 / max(options.minimumElementsPerTwoPi, 4)
        let linear = max(options.characteristicLengthMaxMillimetres * options.meshSizeFactor / 5, 0.005)
        return (linear, min(max(angular, 5), 45))
    }

    /// DRAW (Tcl) script: read, scale, mesh, write a binary STL. The
    /// `KERNFIELD_PHASE` lines drive the progress display. With a selection
    /// the assembly is read with its structure (XDE), left-out parts are
    /// dropped and mirrored parts added before meshing.
    static func scriptContents(
        stepPath: String,
        stlPath: String,
        options: STEPTessellationOptions,
        selection: STEPAssemblySelection? = nil
    ) -> String {
        let (linear, angular) = deflection(for: options)
        let scale = max(options.unitScale, 1e-12)
        let reading: String
        let shape: String
        if let selection, !selection.isEmpty {
            reading = selectionReadingScript(stepPath: stepPath, selection: selection)
            shape = "kf_sel"
        } else {
            reading = "pload MODELING DATAEXCHANGE\nputs \"KERNFIELD_PHASE read\"\ntestreadstep {\(stepPath)} s\n"
            shape = "s"
        }
        let scaling = abs(scale - 1) < 1e-12 ? "" : "tscale \(shape) 0 0 0 \(format(scale))\n"
        return reading + """
        \(scaling)puts "KERNFIELD_PHASE mesh"
        incmesh \(shape) \(format(linear)) -a \(format(angular)) -parallel
        puts "KERNFIELD_PHASE write"
        writestl \(shape) {\(stlPath)} 1
        puts "KERNFIELD_PHASE done"
        exit

        """
    }

    /// Reads the STEP with XDE and walks its instance tree in the same
    /// depth-first order as the structure script, collecting the shapes of
    /// the selection into the compound `kf_sel` (file units, located).
    static func selectionReadingScript(stepPath: String, selection: STEPAssemblySelection) -> String {
        func tclList(_ paths: Set<String>) -> String { paths.sorted().joined(separator: " ") }
        let plane = selection.mirrorPlane
        var normal = [0, 0, 0]
        normal[plane.axis.index] = 1
        var point = [0.0, 0.0, 0.0]
        point[plane.axis.index] = plane.offset
        let mirror = "\(format(point[0])) \(format(point[1])) \(format(point[2])) \(normal[0]) \(normal[1]) \(normal[2])"
        return """
        pload MODELING DATAEXCHANGE OCAF XDE
        puts "KERNFIELD_PHASE read"
        ReadStep D {\(stepPath)}
        puts "KERNFIELD_PHASE select"
        array set kf_excl {}
        foreach p {\(tclList(selection.excludedPaths))} { set kf_excl($p) 1 }
        array set kf_mir {}
        foreach p {\(tclList(selection.mirroredPaths))} { set kf_mir($p) 1 }
        array set kf_desc {}
        foreach p {\(tclList(selection.pathsToDescend))} { set kf_desc($p) 1 }
        \(rootsScript)
        set kf_list {}
        set kf_m 0
        while {[llength $kf_stack] > 0} {
          lassign [lindex $kf_stack end] L shp path nm mir
          set kf_stack [lrange $kf_stack 0 end-1]
          if {[info exists kf_excl($path)]} continue
          if {[info exists kf_mir($path)]} { set mir 1 }
          if {[info exists kf_desc($path)] && [string first "Assembly" [XLabelInfo D $L]] >= 0} {
            explode $shp
            set kids {}
            set i 0
            foreach c [Children D $L] {
              if {[string first "Component" [XLabelInfo D $c]] < 0} continue
              incr i
              lappend kids [list [string trim [XGetReferredShape D $c]] ${shp}_$i $path.$i "" $mir]
            }
            set kf_stack [concat $kf_stack [lreverse $kids]]
          } else {
            lappend kf_list $shp
            if {$mir} {
              incr kf_m
              tcopy $shp kf_m$kf_m
              tmirror kf_m$kf_m \(mirror)
              lappend kf_list kf_m$kf_m
            }
          }
        }
        puts "KERNFIELD_SELECTED [llength $kf_list]"
        if {[llength $kf_list] == 0} { puts "KERNFIELD_EMPTY_SELECTION"; exit }
        eval compound $kf_list kf_sel

        """
    }

    /// Free top-level shapes of the XDE document as the walk's start stack.
    private static let rootsScript = """
    set kf_roots {}
    foreach l [XGetTopLevelShapes D] { if {[string first "don't used" [XLabelInfo D $l]] >= 0} { lappend kf_roots $l } }
    set kf_stack {}
    set kf_i 0
    foreach r $kf_roots {
      incr kf_i
      XGetShape kfs$kf_i D $r
      set nm ""
      catch {set nm [GetName D $r]}
      lappend kf_stack [list $r kfs$kf_i $kf_i $nm 0]
    }
    set kf_stack [lreverse $kf_stack]
    """

    /// Structure script: reads the assembly tree, writes the listing
    /// `structure.tsv` (`A path name` / `P path name index`) and one binary
    /// STL per part. Each part is meshed for its own size (a 1/300 of its
    /// diagonal, 20°, never finer than 1/4000 of the assembly), so a thin
    /// wing keeps its profile next to the chassis. The assembly size comes
    /// from the finite part boxes only: a construction plane or axis in the
    /// file reports ±1e100 and would otherwise make every part a coarse blob.
    static func structureScriptContents(stepPath: String, outputDirectory: String) -> String {
        """
        pload MODELING DATAEXCHANGE OCAF XDE
        puts "KERNFIELD_PHASE read"
        ReadStep D {\(stepPath)}
        puts "KERNFIELD_PHASE structure"
        set kf_out [open [file join {\(outputDirectory)} structure.tsv] w]
        fconfigure $kf_out -encoding utf-8
        \(rootsScript)
        set kf_part 0
        set kf_leaves {}
        set kf_lo {1e300 1e300 1e300}
        set kf_hi {-1e300 -1e300 -1e300}
        while {[llength $kf_stack] > 0} {
          lassign [lindex $kf_stack end] L shp path nm mir
          set kf_stack [lrange $kf_stack 0 end-1]
          if {[string first "Assembly" [XLabelInfo D $L]] >= 0} {
            puts $kf_out "A\t$path\t$nm"
            explode $shp
            set kids {}
            set i 0
            foreach c [Children D $L] {
              if {[string first "Component" [XLabelInfo D $c]] < 0} continue
              incr i
              set ref [string trim [XGetReferredShape D $c]]
              set cn ""
              catch {set cn [GetName D $c]}
              if {$cn eq "" || [string match "=>*" $cn]} { set cn ""; catch {set cn [GetName D $ref]} }
              lappend kids [list $ref ${shp}_$i $path.$i $cn 0]
            }
            set kf_stack [concat $kf_stack [lreverse $kids]]
          } else {
            incr kf_part
            puts $kf_out "P\t$path\t$nm\t$kf_part"
            set pd -1
            catch {
              set pb [bounding $shp]
              set finite 1
              foreach v $pb { if {abs($v) > 1e9} { set finite 0 } }
              if {$finite} {
                set pd [expr {sqrt(pow([lindex $pb 3]-[lindex $pb 0],2)+pow([lindex $pb 4]-[lindex $pb 1],2)+pow([lindex $pb 5]-[lindex $pb 2],2))}]
                foreach k {0 1 2} {
                  lset kf_lo $k [expr {min([lindex $kf_lo $k], [lindex $pb $k])}]
                  lset kf_hi $k [expr {max([lindex $kf_hi $k], [lindex $pb [expr {$k + 3}]])}]
                }
              }
            }
            lappend kf_leaves [list $shp $kf_part $pd]
          }
        }
        close $kf_out
        set kf_size 0
        if {[lindex $kf_hi 0] >= [lindex $kf_lo 0]} {
          set kf_size [expr {sqrt(pow([lindex $kf_hi 0]-[lindex $kf_lo 0],2)+pow([lindex $kf_hi 1]-[lindex $kf_lo 1],2)+pow([lindex $kf_hi 2]-[lindex $kf_lo 2],2))}]
        }
        if {$kf_size <= 0} { set kf_size 1000 }
        puts "KERNFIELD_SIZE $kf_size"
        puts "KERNFIELD_PHASE mesh"
        foreach leaf $kf_leaves {
          lassign $leaf shp idx pd
          if {$pd > 0} {
            set def [expr {max($pd / 300.0, $kf_size / 4000.0)}]
          } else {
            set def [expr {$kf_size / 1000.0}]
          }
          catch {incmesh $shp $def -a 20}
          catch {writestl $shp [file join {\(outputDirectory)} p$idx.stl] 1}
          catch {unset $shp}
        }
        puts "KERNFIELD_PHASE done"
        exit

        """
    }

    static func tessellate(
        masterURL: URL,
        outputSTL: URL,
        options: STEPTessellationOptions,
        selection: STEPAssemblySelection? = nil,
        cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil,
        memoryLimitBytes: UInt64 = STEPImportLimits.gmshMemoryLimitBytes()
    ) throws {
        try? FileManager.default.removeItem(at: outputSTL)
        do {
            let markers = try run(
                script: scriptContents(stepPath: masterURL.path, stlPath: outputSTL.path, options: options, selection: selection),
                masterURL: masterURL, cancellation: cancellation, progress: progress, memoryLimitBytes: memoryLimitBytes
            )
            if markers.contains(where: { $0.contains("KERNFIELD_EMPTY_SELECTION") }) {
                throw GeometryImportError.emptySTEPSelection
            }
            guard STEPImportLimits.binarySTLTriangleCount(at: outputSTL).map({ $0 > 0 }) == true else {
                throw GmshSTEPConverterError.failed(L("OpenCASCADE could not tessellate the STEP file."))
            }
        } catch {
            try? FileManager.default.removeItem(at: outputSTL)
            throw error
        }
    }

    /// Writes the selected parts (mirrored copies included) as a new STEP
    /// for the Gmsh path, which needs a STEP to build the CAD-face catalog
    /// or to fuse bodies. Unscaled: Gmsh applies the unit scale itself.
    static func writeSelectedSTEP(
        masterURL: URL,
        selection: STEPAssemblySelection,
        to outputURL: URL,
        cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil
    ) throws {
        try? FileManager.default.removeItem(at: outputURL)
        let script = selectionReadingScript(stepPath: masterURL.path, selection: selection) + """
        puts "KERNFIELD_PHASE write"
        XNewDoc kf_doc
        XAddShape kf_doc kf_sel 0
        WriteStep kf_doc {\(outputURL.path)}
        puts "KERNFIELD_PHASE done"
        exit

        """
        let markers = try run(script: script, masterURL: masterURL, cancellation: cancellation, progress: progress)
        if markers.contains(where: { $0.contains("KERNFIELD_EMPTY_SELECTION") }) {
            throw GeometryImportError.emptySTEPSelection
        }
        guard STEPImportLimits.fileSize(outputURL) > 0 else {
            throw GmshSTEPConverterError.failed(L("OpenCASCADE could not write the selected parts."))
        }
    }

    /// Reads the assembly tree and a coarse mesh per part. The parts are
    /// merged into `previewSTL` (in tree order); the per-part files go away.
    static func readStructure(
        masterURL: URL,
        previewSTL: URL,
        cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil
    ) throws -> STEPAssemblyStructure {
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory.appendingPathComponent("kernfield-occ-structure-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }
        _ = try run(
            script: structureScriptContents(stepPath: masterURL.path, outputDirectory: work.path),
            masterURL: masterURL, cancellation: cancellation, progress: progress
        )
        let listingURL = work.appendingPathComponent("structure.tsv")
        guard let listing = try? String(contentsOf: listingURL, encoding: .utf8), !listing.isEmpty else {
            throw GmshSTEPConverterError.failed(L("OpenCASCADE could not read the assembly structure."))
        }
        progress?(STEPImportProgress(phase: .loadingMesh))
        let partLines = listing.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("P\t") }
        var counts: [Int] = []
        counts.reserveCapacity(partLines.count)
        var body = Data()
        for index in 1...max(partLines.count, 1) where !partLines.isEmpty {
            try cancellation?.throwIfCancelled()
            let url = work.appendingPathComponent("p\(index).stl")
            guard let data = try? Data(contentsOf: url), data.count >= 84,
                  let count = STEPImportLimits.binarySTLTriangleCount(at: url) else {
                counts.append(0)
                continue
            }
            counts.append(count)
            body.append(data.subdata(in: 84..<(84 + count * 50)))
        }
        let total = counts.reduce(0, +)
        guard total > 0 else {
            throw GmshSTEPConverterError.failed(L("OpenCASCADE could not tessellate the STEP file."))
        }
        var header = Data(count: 80)
        header.replaceSubrange(0..<9, with: Data("kernfield".utf8))
        var littleEndian = UInt32(total).littleEndian
        header.append(Data(bytes: &littleEndian, count: 4))
        try (header + body).write(to: previewSTL, options: .atomic)
        return STEPAssemblyStructure.parse(listing: listing, triangleCounts: counts, previewSTLURL: previewSTL)
    }

    /// Runs one DRAW script with progress, cancel, memory and time limits.
    /// Returns the `KERNFIELD_` marker lines of a run that reached its end.
    @discardableResult
    static func run(
        script: String,
        masterURL: URL,
        cancellation: STEPImportCancellation?,
        progress: (@Sendable (STEPImportProgress) -> Void)?,
        memoryLimitBytes: UInt64 = STEPImportLimits.gmshMemoryLimitBytes()
    ) throws -> [String] {
        try cancellation?.throwIfCancelled()
        guard let executable = drawExecutable() else { throw GmshSTEPConverterError.gmshNotFound }
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-occ-\(UUID().uuidString).tcl")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: scriptURL) }
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-occ-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)
        defer {
            try? logHandle.close()
            try? FileManager.default.removeItem(at: logURL)
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["-b", "-f", scriptURL.path]
        process.standardOutput = logHandle
        process.standardError = logHandle
        // After a Tcl error DRAW leaves batch mode and waits for commands on
        // stdin; with no input it exits instead of hanging.
        process.standardInput = FileHandle.nullDevice
        try process.run()
        KernfieldManagedProcessRegistry.shared.register(process)
        cancellation?.attach(process)
        defer {
            cancellation?.detach()
            KernfieldManagedProcessRegistry.shared.unregister(process)
        }
        let timeout = STEPImportLimits.tessellationTimeout(forSTEPBytes: STEPImportLimits.fileSize(masterURL))
        let outcome = GmshSTEPConverter.waitForLocalTessellation(
            process, timeout: timeout, logURL: logURL, memoryLimitBytes: memoryLimitBytes,
            cancellation: cancellation, progress: progress
        )
        try? logHandle.synchronize()
        let output = GmshSTEPConverter.logTail(logURL)
        switch outcome.result {
        case .finished: break
        case .cancelled:
            throw GeometryImportError.cancelled
        case .timedOut:
            throw GmshSTEPConverterError.timedOut(minutes: Int(timeout / 60))
        case .memoryLimitExceeded:
            throw GmshSTEPConverterError.memoryLimitExceeded(limitBytes: memoryLimitBytes)
        }
        if process.terminationReason == .uncaughtSignal {
            throw GmshSTEPConverterError.crashed(signal: process.terminationStatus, problems: outcome.problems)
        }
        GmshSTEPConverter.lastLog = (outcome.markers + [output]).joined(separator: "\n")
        if outcome.markers.contains(where: { $0.contains("KERNFIELD_EMPTY_SELECTION") }) {
            return outcome.markers
        }
        guard outcome.markers.contains(where: { $0.contains("KERNFIELD_PHASE done") }) else {
            let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GmshSTEPConverterError.failed(
                detail.isEmpty ? L("OpenCASCADE could not tessellate the STEP file.") : detail
            )
        }
        return outcome.markers
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.6g", value)
    }
}
