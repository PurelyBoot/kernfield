import Foundation

/// Typed module configuration belongs to the application layer; the document stores JSON.
struct WorkbenchProjectSettings {
    var cfd: CFDAnalysisSettings?
    var fem: FEMAnalysisSettings?
    var topology: TopologyOptimizationSettings?
    var thermal: ThermalAnalysisSettings?
    var rocket: RocketEngineSettings?
    var rocketJet: RocketJetSimulationSettings?
    var rocketCurves: RocketFlightCurvesSettings?
    var formulaStudent: FormulaStudentSettings?
    var gears: GearSizingSettings?
    var suspension: SuspensionSettings?
    var laminate: LaminateSettings?
    var parametricCAD: CADPartDocument?
    var generativeDesign: GenerativeDesignSettings?
    var missionPlanning: MissionPlanningSettings?
    var aeroVariants: AeroVariantStudy?

    init(project: EngineeringProject) throws {
        var c = project.moduleConfigurations
        let geometry = project.geometryReferences.first(where: { $0.id == project.activeGeometryID })
            ?? project.geometryReferences.first
        if let geometrySettings = geometry?.moduleConfigurations {
            for key in ["cfd.openfoam", "fem.calculix", "optimization"] {
                c[key] = geometrySettings[key]
            }
        }
        cfd = try c["cfd.openfoam"]?.decode(CFDAnalysisSettings.self)
        fem = try c["fem.calculix"]?.decode(FEMAnalysisSettings.self)
        topology = try c["optimization"]?.decode(TopologyOptimizationSettings.self)
        thermal = try c["thermal.lumped"]?.decode(ThermalAnalysisSettings.self)
        rocket = try c["propulsion.liquidRocket"]?.decode(RocketEngineSettings.self)
        rocketJet = try c["propulsion.liquidRocket.jet"]?.decode(RocketJetSimulationSettings.self)
        rocketCurves = try c["propulsion.liquidRocket.curves"]?.decode(RocketFlightCurvesSettings.self)
        formulaStudent = try c["vehicle.formulaStudent"]?.decode(FormulaStudentSettings.self)
        gears = try c["transmission.gears"]?.decode(GearSizingSettings.self)
        suspension = try? c[SuspensionModule.moduleID]?.decode(SuspensionSettings.self)
        laminate = try? c[LaminateModule.moduleID]?.decode(LaminateSettings.self)
        parametricCAD = try c["geometry.parametricCAD"]?.decode(CADPartDocument.self)
        generativeDesign = try? c[WorkbenchModel.generativeDesignConfigurationKey]?.decode(GenerativeDesignSettings.self)
        missionPlanning = try? c[WorkbenchModel.missionPlanningConfigurationKey]?.decode(MissionPlanningSettings.self)
        aeroVariants = try? c[WorkbenchModel.aeroVariantsConfigurationKey]?.decode(AeroVariantStudy.self)
    }

    @MainActor
    func apply(to model: WorkbenchModel) {
        if let cfd { model.cfdSettings = cfd }
        if let fem { model.femSettings = fem }
        if let topology { model.topoSettings = topology }
        if let thermal { model.thermalSettings = thermal }
        if let rocket { model.rocketSettings = rocket }
        if let rocketJet { model.rocketJetSettings = rocketJet }
        if let rocketCurves { model.rocketCurveSettings = rocketCurves }
        if let formulaStudent { model.formulaStudentSettings = formulaStudent }
        if let gears { model.gearSizingSettings = gears }
        if let suspension { model.suspensionSettings = suspension }
        if let laminate { model.laminateSettings = laminate }
        if let parametricCAD { model.cadDocument = parametricCAD }
        if let generativeDesign { model.generativeDesign.settings = generativeDesign }
        if let missionPlanning { model.missionPlanningSettings = missionPlanning }
        model.aeroVariantStudy = aeroVariants
    }
}

extension WorkbenchModel {
    func captureModuleConfigurations() throws {
        linkUsedMaterials()
        var configurations = project.moduleConfigurations // Preserve unknown modules.
        configurations["cfd.openfoam"] = try configurationCache.configuration("cfd.openfoam", of: cfdSettings)
        configurations["fem.calculix"] = try configurationCache.configuration("fem.calculix", of: femSettings)
        configurations["optimization"] = try configurationCache.configuration("optimization", of: topoSettings)
        configurations["thermal.lumped"] = try configurationCache.configuration("thermal.lumped", of: thermalSettings)
        configurations["propulsion.liquidRocket"] = try configurationCache.configuration("propulsion.liquidRocket", of: rocketSettings)
        configurations["propulsion.liquidRocket.jet"] = try configurationCache.configuration("propulsion.liquidRocket.jet", of: rocketJetSettings)
        configurations["propulsion.liquidRocket.curves"] = try configurationCache.configuration("propulsion.liquidRocket.curves", of: rocketCurveSettings)
        configurations["vehicle.formulaStudent"] = try configurationCache.configuration("vehicle.formulaStudent", of: formulaStudentSettings)
        configurations["transmission.gears"] = try configurationCache.configuration("transmission.gears", of: gearSizingSettings)
        configurations[SuspensionModule.moduleID] = try configurationCache.configuration(SuspensionModule.moduleID, of: suspensionSettings)
        configurations[LaminateModule.moduleID] = try configurationCache.configuration(LaminateModule.moduleID, of: laminateSettings)
        configurations["geometry.parametricCAD"] = try configurationCache.configuration("geometry.parametricCAD", of: cadDocument)
        configurations[Self.generativeDesignConfigurationKey] = try configurationCache.configuration(Self.generativeDesignConfigurationKey, of: generativeDesign.settings)
        configurations[Self.missionPlanningConfigurationKey] = try configurationCache.configuration(Self.missionPlanningConfigurationKey, of: missionPlanningSettings)
        if let aeroVariantStudy {
            configurations[Self.aeroVariantsConfigurationKey] = try configurationCache.configuration(Self.aeroVariantsConfigurationKey, of: aeroVariantStudy)
        } else {
            configurations.removeValue(forKey: Self.aeroVariantsConfigurationKey)
        }
        // Assigning redraws every view of the project, so only real changes are written.
        if project.moduleConfigurations != configurations { project.moduleConfigurations = configurations }
        if let index = project.geometryReferences.firstIndex(where: isActiveGeometryReference) {
            let id = project.geometryReferences[index].id
            if project.activeGeometryID != id { project.activeGeometryID = id }
            var geometrySettings = project.geometryReferences[index].moduleConfigurations ?? [:]
            for key in ["cfd.openfoam", "fem.calculix", "optimization"] { geometrySettings[key] = configurations[key] }
            if project.geometryReferences[index].moduleConfigurations != geometrySettings {
                project.geometryReferences[index].moduleConfigurations = geometrySettings
            }
        }
    }

    func ensureProjectCanChange() throws {
        guard !isComputeBusy, !isSimulationRunning, !isFEMSimulationRunning, !isGeometrySplitBusy else {
            throw ProjectStoreError.writeFailed(L("Finish the active operation before changing projects."))
        }
    }

    func resetProjectModuleState() {
        cfdSettings = .standard
        femSettings = .standard
        topoSettings = .standard
        thermalSettings = .standard
        rocketSettings = .standard
        rocketJetSettings = RocketJetSimulationSettings()
        rocketCurveSettings = RocketFlightCurvesSettings()
        rocketJetResult = nil
        gearSizingSettings = .standard
        suspensionSettings = SuspensionSettings()
        laminateSettings = LaminateSettings()
        formulaStudentSettings = .standard
        cadDocument = .standard
        generativeDesign.reset()
        missionPlanningSettings = .standard
        aeroVariantStudy = nil
        cfdStep = .caseType
        femStep = .setup
        topoStep = .setup
        thermalStep = .setup
        rocketStep = .cycle
        formulaStudentSettings = .standard
        topoCasePath = ""
        topoDensityField = nil
        topoOptimizationResult = nil
        topoSolvedSettings = nil
        topoStatusText = L("Experimental geometry proposal. Solve FEM first; re-solve every modified geometry to validate it.")
        thermalResult = nil
        thermalResultsMesh = nil
        thermalPreviewField = .temperature
        thermalStatusText = L("Define bodies, heat sources and conductances, then solve the lumped network.")
        rocketPerformance = nil
        rocketPlumeSketch = nil
        rocketNozzleContour = nil
        rocketStatusText = L("Pick cycle & propellant, then evaluate ideal thrust / Isp.")
        computeProgress = 0
        computeDetail = ""
        toolchainHelp = nil
    }
}
