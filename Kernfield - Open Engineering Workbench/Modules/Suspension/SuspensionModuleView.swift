//
//  SuspensionModuleView.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI
import Charts
import simd

struct SuspensionModule: WorkbenchModule {
    static let moduleID = "vehicle.suspension"
    let id = SuspensionModule.moduleID
    var title: String { L("Suspension") }
    var subtitle: String { L("Double wishbone: kinematics, wheel loads, FEM load cases") }
    let capabilities: Set<ModuleCapability> = [.vehicleDynamics, .fem]
    func makeRootView() -> AnyView { AnyView(SuspensionModuleView()) }
}

struct SuspensionModuleView: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var upperFace: UUID?
    @State private var lowerFace: UUID?
    @State private var tieFace: UUID?
    @State private var message = ""

    var body: some View {
        @Bindable var model = model
        let settings = model.suspensionSettings
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(L("Suspension")).font(.largeTitle.weight(.semibold))
                    ModuleMaturityBadge(maturity: SuspensionModule().maturity)
                }
                Text(L("Left wheel, double wishbone with pushrod. x forward, y left, z up, in millimetres; origin on the ground below the middle of the axle."))
                    .foregroundStyle(.secondary)
                hardpoints($model.suspensionSettings)
                kinematics(settings)
                vehicle($model.suspensionSettings)
                manoeuvres($model.suspensionSettings)
                forces(settings)
                handOver($model.suspensionSettings)
            }
            .padding(24)
            .frame(maxWidth: 1_000, alignment: .leading)
        }
        .onDisappear { if model.projectBundleURL != nil { try? model.saveProject() } }
    }

    private func number(_ title: String, _ value: Binding<Double>, unit: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, value: value, format: .number.precision(.fractionLength(0...2))).labelsHidden()
                    .multilineTextAlignment(.trailing).frame(width: 80)
                Text(unit).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
            }
        }
    }

    private func hardpoints(_ settings: Binding<SuspensionSettings>) -> some View {
        GroupBox(L("Hardpoints in the design position")) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                GridRow {
                    Text(L("Point"))
                    ForEach(["x", "y", "z"], id: \.self) { Text(verbatim: "\($0) [mm]") }
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(SuspensionHardpoints.titles, id: \.1) { path, title in
                    GridRow {
                        Text(title)
                        ForEach(0..<3, id: \.self) { axis in
                            TextField(title, value: Binding(
                                get: { settings.wrappedValue.points[keyPath: path][axis] },
                                set: { settings.wrappedValue.points[keyPath: path][axis] = $0 }
                            ), format: .number.precision(.fractionLength(0...2)))
                            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 80)
                            .accessibilityLabel("\(title) \(["x", "y", "z"][axis])")
                        }
                    }
                }
            }
            .padding(6)
            Picker(L("Pushrod acts on"), selection: settings.pushrodArm) {
                Text(L("Lower wishbone")).tag(SuspensionSettings.Arm.lower)
                Text(L("Upper wishbone")).tag(SuspensionSettings.Arm.upper)
            }
            .frame(maxWidth: 340)
            HStack(alignment: .top, spacing: 24) {
                VStack {
                    number(L("Static camber"), settings.staticCamberDegrees, unit: "°")
                    number(L("Static toe-in"), settings.staticToeInDegrees, unit: "°")
                    number(L("Tyre radius"), settings.tyreRadius, unit: "mm")
                }
                VStack {
                    number(L("Bump travel"), settings.bumpTravel, unit: "mm")
                    number(L("Rebound travel"), settings.reboundTravel, unit: "mm")
                }
            }
            .padding(6)
        }
    }

    @ViewBuilder private func kinematics(_ settings: SuspensionSettings) -> some View {
        let result = Result { try SuspensionSolver.kinematics(settings) }
        GroupBox(L("Kinematics over wheel travel")) {
            switch result {
            case .failure(let error):
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding(6)
            case .success(let k):
                let poses = stride(from: 0, to: k.poses.count, by: max(k.poses.count / 80, 1)).map { k.poses[$0] }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 20) {
                        chart(L("Camber [°]"), poses, \.camberDegrees)
                        chart(L("Toe-in [°]"), poses, \.toeInDegrees)
                    }
                    let design = SuspensionSolver.designPose(settings)
                    Text(String(format: L("Roll centre %.0f mm · caster %.1f° · kingpin inclination %.1f° · pushrod moves %.2f mm per mm of wheel travel"),
                                k.rollCentreHeight, design.casterDegrees, design.kingpinDegrees, k.pushrodRatio))
                        .font(.callout).textSelection(.enabled)
                }
                .padding(6)
            }
        }
    }

    private func chart(_ title: String, _ poses: [SuspensionPose], _ value: KeyPath<SuspensionPose, Double>) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.caption.weight(.semibold))
            Chart(Array(poses.enumerated()), id: \.offset) { item in
                LineMark(x: .value(L("Wheel travel [mm]"), item.element.travel), y: .value(title, item.element[keyPath: value]))
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxisLabel(L("Wheel travel [mm]"))
            .frame(height: 170)
        }
    }

    private func vehicle(_ settings: Binding<SuspensionSettings>) -> some View {
        GroupBox(L("Vehicle")) {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading) {
                    Picker(L("This corner is on the"), selection: settings.axle) {
                        Text(L("Front axle")).tag(SuspensionSettings.Axle.front)
                        Text(L("Rear axle")).tag(SuspensionSettings.Axle.rear)
                    }
                    number(L("Mass with driver"), settings.massKg, unit: "kg")
                    number(L("Weight on the front axle"), settings.frontMassPercent, unit: "%")
                    number(L("Centre of gravity height"), settings.centreOfGravityHeight, unit: "mm")
                    number(L("Wheelbase"), settings.wheelbase, unit: "mm")
                    number(L("Front track"), settings.frontTrack, unit: "mm")
                    number(L("Rear track"), settings.rearTrack, unit: "mm")
                }
                VStack(alignment: .leading) {
                    number(L("Front share of roll stiffness"), settings.frontRollStiffnessPercent, unit: "%")
                    number(L("Front downforce"), settings.frontDownforce, unit: "N")
                    number(L("Rear downforce"), settings.rearDownforce, unit: "N")
                    Picker(L("Driven wheels"), selection: settings.drive) {
                        Text(L("Front axle")).tag(SuspensionSettings.Drive.front)
                        Text(L("Rear axle")).tag(SuspensionSettings.Drive.rear)
                        Text(L("All")).tag(SuspensionSettings.Drive.all)
                    }
                    Toggle(L("Drive through a half shaft (motor on the chassis)"), isOn: settings.inboardDrive)
                    Toggle(L("Brake caliper on the upright"), isOn: settings.outboardBrakes)
                }
            }
            .padding(6)
        }
    }

    private func manoeuvres(_ settings: Binding<SuspensionSettings>) -> some View {
        GroupBox(L("Manoeuvres")) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                GridRow {
                    Text(L("Name"))
                    Text(L("Forward [g]"))
                    Text(L("To the left [g]"))
                    Text(L("Wheel load ×"))
                    Text(verbatim: "")
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(settings.loadCases) { $item in
                    GridRow {
                        TextField(L("Name"), text: $item.name).labelsHidden().frame(width: 260)
                        TextField(L("Forward [g]"), value: $item.longitudinal, format: .number).labelsHidden().frame(width: 80)
                        TextField(L("To the left [g]"), value: $item.lateral, format: .number).labelsHidden().frame(width: 80)
                        TextField(L("Wheel load ×"), value: $item.verticalFactor, format: .number).labelsHidden().frame(width: 80)
                        Button(L("Remove"), systemImage: "trash") { settings.wrappedValue.loadCases.removeAll { $0.id == item.id } }
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .padding(6)
            Button(L("Add manoeuvre"), systemImage: "plus") { settings.wrappedValue.loadCases.append(.init(name: L("Manoeuvre"))) }
        }
    }

    private func forces(_ settings: SuspensionSettings) -> some View {
        GroupBox(L("Forces on the upright")) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(settings.loadCases) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.headline)
                        switch Result(catching: { try SuspensionSolver.forces(settings, item) }) {
                        case .success(let f):
                            Text(verbatim: "\(L("Wheel contact")): \(Self.text(f.wheel))   \(L("Upper ball joint")): \(Self.text(f.upperJoint))   \(L("Lower ball joint")): \(Self.text(f.lowerJoint))")
                            Text(String(format: L("Tie rod %+.0f N · pushrod %+.0f N compression · legs of the wishbone without pushrod %+.0f / %+.0f N (front / rear, + tension)"),
                                        f.tieRodAxial, f.pushrodCompression, f.freeArmFront, f.freeArmRear))
                            if f.wheelLifted {
                                Label(L("This wheel lifts off. The load it loses is not added to the other wheels."), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            }
                        case .failure(let error):
                            Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                    }
                    .font(.callout.monospacedDigit()).textSelection(.enabled)
                }
                Text(L("Quasi-static, design position, rigid links, tyre force at the contact point without self-aligning torque. No safety factor is included."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static func text(_ v: SIMD3<Double>) -> String { String(format: "(%.0f, %.0f, %.0f) N", v.x, v.y, v.z) }

    private func handOver(_ settings: Binding<SuspensionSettings>) -> some View {
        let loads = model.femSettings.surfaceLoads
        return GroupBox(L("Hand over to the FEM (upright)")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("In the FEM module, give the upright one load on each joint face and hold it at the wheel bearing. Then choose those faces here: each manoeuvre becomes a FEM load case."))
                    .foregroundStyle(.secondary)
                if loads.isEmpty {
                    Text(L("The FEM has no loads yet."))
                } else {
                    facePicker(L("Upper ball joint"), $upperFace, loads)
                    facePicker(L("Lower ball joint"), $lowerFace, loads)
                    facePicker(L("Tie rod"), $tieFace, loads)
                }
                HStack {
                    axisPicker(L("Forward in the part"), settings.partForward)
                    axisPicker(L("Up in the part"), settings.partUp)
                }
                Button(L("Create FEM load cases"), action: create).disabled(loads.isEmpty)
                if !message.isEmpty { Text(message).font(.callout) }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func facePicker(_ title: String, _ selection: Binding<UUID?>, _ loads: [FEMSurfaceLoad]) -> some View {
        Picker(title, selection: selection) {
            Text(L("Choose…")).tag(UUID?.none)
            ForEach(loads) { Text($0.name).tag(UUID?.some($0.id)) }
        }
        .frame(maxWidth: 420)
    }

    private func axisPicker(_ title: String, _ selection: Binding<SuspensionPartAxis>) -> some View {
        Picker(title, selection: selection) {
            ForEach(SuspensionPartAxis.allCases) { Text(verbatim: $0.rawValue).tag($0) }
        }
        .frame(maxWidth: 240)
    }

    private func create() {
        func region(_ id: UUID?) -> FEMFaceRegion? { model.femSettings.surfaceLoads.first { $0.id == id }?.region }
        do {
            let cases = try SuspensionSolver.femLoadCases(model.suspensionSettings, base: model.femSettings.currentLoadCase(named: ""),
                                                          upper: region(upperFace), lower: region(lowerFace), tie: region(tieFace))
            model.femSettings.loadCases.append(contentsOf: cases)
            message = L("\(cases.count) load cases added. Select one in the FEM module to solve it.")
        } catch {
            message = error.localizedDescription
        }
    }
}
