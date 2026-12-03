//
//  MissionPlanningSettings.swift
//  Kernfield - Open Engineering Workbench
//
//  Project-persisted state of the Mission Planning module: all mission plans of
//  the project, the active plan, and the user's own launch sites and engines.
//  Stored as JSON under `moduleConfigurations["mission.planning"]`.
//

import Foundation

extension WorkbenchModel {
    nonisolated static let missionPlanningConfigurationKey = "mission.planning"
}

struct MissionPlanningSettings: Codable, Equatable, Sendable {
    var plans: [MissionPlan]
    /// Index into `plans`; clamped on read.
    var activePlanIndex: Int
    /// User-defined launch sites (ids start with `custom-`).
    var customSites: [LaunchSite]
    /// User-defined engines (ids start with `custom-`).
    var customEngines: [MissionEngine]

    init(plans: [MissionPlan], activePlanIndex: Int = 0,
         customSites: [LaunchSite] = [], customEngines: [MissionEngine] = []) {
        self.plans = plans
        self.activePlanIndex = activePlanIndex
        self.customSites = customSites
        self.customEngines = customEngines
    }

    /// Tolerant decoding: missing keys fall back to defaults so older or
    /// partially written project files still open.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plans = try c.decodeIfPresent([MissionPlan].self, forKey: .plans) ?? []
        activePlanIndex = try c.decodeIfPresent(Int.self, forKey: .activePlanIndex) ?? 0
        customSites = try c.decodeIfPresent([LaunchSite].self, forKey: .customSites) ?? []
        customEngines = try c.decodeIfPresent([MissionEngine].self, forKey: .customEngines) ?? []
    }

    static let standard = MissionPlanningSettings(plans: [.twoStageLEOExample])

    // MARK: Lookup

    var allSites: [LaunchSite] { LaunchSite.all + customSites }
    var allEngines: [MissionEngine] { MissionEngine.library + customEngines }

    /// Presets win over custom entries with the same id.
    func site(id: String) -> LaunchSite? {
        LaunchSite.named(id) ?? customSites.first { $0.id == id }
    }

    func engine(id: String) -> MissionEngine? {
        MissionEngine.named(id) ?? customEngines.first { $0.id == id }
    }

    var clampedActiveIndex: Int? {
        plans.isEmpty ? nil : min(max(0, activePlanIndex), plans.count - 1)
    }

    var activePlan: MissionPlan? {
        clampedActiveIndex.map { plans[$0] }
    }

    /// Analysis that also resolves the project's custom launch sites.
    func analyze(_ plan: MissionPlan) -> MissionAnalysis {
        MissionPlanning.analyze(plan, body: CelestialBody.named(plan.bodyId), site: site(id: plan.launchSiteId))
    }

    // MARK: Editing

    mutating func addPlan(_ plan: MissionPlan) {
        plans.append(plan)
        activePlanIndex = plans.count - 1
    }

    mutating func removeActivePlan() {
        guard let index = clampedActiveIndex else { return }
        plans.remove(at: index)
        activePlanIndex = max(0, min(index, plans.count - 1))
    }

    @discardableResult
    mutating func addCustomSite(name: String, bodyId: String, latitudeDegrees: Double,
                                longitudeDegrees: Double, altitudeMetres: Double) -> LaunchSite {
        let site = LaunchSite(id: "custom-\(UUID().uuidString.prefix(8).lowercased())", name: name,
                              bodyId: bodyId, latitudeDegrees: latitudeDegrees,
                              longitudeDegrees: longitudeDegrees, altitudeMetres: altitudeMetres)
        customSites.append(site)
        return site
    }

    @discardableResult
    mutating func addCustomEngine(copying engine: MissionEngine, name: String) -> MissionEngine {
        var copy = engine
        copy.id = "custom-\(UUID().uuidString.prefix(8).lowercased())"
        copy.name = name
        customEngines.append(copy)
        return copy
    }
}

extension MissionPlan {
    /// Two-stage reference vehicle to 200 km circular LEO from KSC (same
    /// numbers as `MissionPlanningModelTests.twoStagePlan`).
    static var twoStageLEOExample: MissionPlan {
        let booster = MissionStage(
            id: "s1", name: "Booster", engine: .raptor3, engineCount: 9,
            propellantMassKg: 1_800_000, dryMassKg: 150_000,
            referenceAreaM2: 70, dragCoefficient: 0.35, burnTimeSeconds: nil)
        let upper = MissionStage(
            id: "s2", name: "Upper stage", engine: .rs25, engineCount: 2,
            propellantMassKg: 450_000, dryMassKg: 40_000,
            referenceAreaM2: 20, dragCoefficient: 0.3, burnTimeSeconds: nil)
        return MissionPlan(
            name: "LEO demo", bodyId: "earth", launchSiteId: "ksc",
            target: OrbitTarget(kind: .circular, bodyId: "earth",
                                periapsisAltitudeMetres: 200_000, apoapsisAltitudeMetres: 200_000,
                                parkingOrbitAltitudeMetres: 200_000, c3Metres2PerS2: 0),
            payloadMassKg: 20_000, stages: [booster, upper],
            launchAzimuthDegrees: 90, pitchOverSeconds: 60)
    }
}
