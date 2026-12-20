//
//  StealthModeController.swift
//  Kernfield - Open Engineering Workbench
//
//  Stealth mode: while active (manually or inside the weekday schedule), the
//  CFD and FEM solvers get only as much CPU as keeps the Mac's fan at its quiet
//  floor. Every few seconds the controller reads temperature and fan speed,
//  asks `StealthRegulator` for a CPU share and applies it to the compute
//  environment (`StealthThrottle`). Running calculations are slowed, never
//  stopped or restarted.
//

import Foundation
import Observation

@MainActor @Observable
final class StealthModeSettings {
    enum Keys {
        static let mode = "Kernfield.stealth.mode"
        static let schedule = "Kernfield.stealth.schedule"
        static let temperatureCeiling = "Kernfield.stealth.temperatureCeilingC"
        static let minimumSharePercent = "Kernfield.stealth.minimumSharePercent"
        static let pendingRestore = "Kernfield.stealth.pendingRestore"
    }

    static let defaultTemperatureCeilingC = 75.0
    static let defaultMinimumSharePercent = 5
    private let defaults: UserDefaults

    var mode: StealthModeSetting { didSet { defaults.set(mode.rawValue, forKey: Keys.mode) } }
    var schedule: StealthSchedule {
        didSet { defaults.set(try? JSONEncoder().encode(schedule), forKey: Keys.schedule) }
    }
    /// Starting temperature ceiling for the regulator, °C.
    var temperatureCeilingC: Double { didSet { defaults.set(temperatureCeilingC, forKey: Keys.temperatureCeiling) } }
    /// Lowest CPU share the solvers keep, percent.
    var minimumSharePercent: Int { didSet { defaults.set(minimumSharePercent, forKey: Keys.minimumSharePercent) } }

    var pendingRestore: StealthPendingRestore? {
        get { defaults.data(forKey: Keys.pendingRestore).flatMap { try? JSONDecoder().decode(StealthPendingRestore.self, from: $0) } }
        set {
            if let newValue { defaults.set(try? JSONEncoder().encode(newValue), forKey: Keys.pendingRestore) }
            else { defaults.removeObject(forKey: Keys.pendingRestore) }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = defaults.string(forKey: Keys.mode).flatMap(StealthModeSetting.init(rawValue:)) ?? .off
        schedule = defaults.data(forKey: Keys.schedule).flatMap { try? JSONDecoder().decode(StealthSchedule.self, from: $0) }
            ?? .weekendNights
        let ceiling = defaults.double(forKey: Keys.temperatureCeiling)
        temperatureCeilingC = ceiling > 0 ? ceiling : Self.defaultTemperatureCeilingC
        let minimum = defaults.integer(forKey: Keys.minimumSharePercent)
        minimumSharePercent = minimum > 0 ? minimum : Self.defaultMinimumSharePercent
    }

    func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        switch mode {
        case .off: return false
        case .always: return true
        case .scheduled: return schedule.isActive(at: date, calendar: calendar)
        }
    }

    var regulatorConfiguration: StealthRegulator.Configuration {
        var configuration = StealthRegulator.Configuration()
        configuration.temperatureCeilingC = min(configuration.hardTemperatureLimitC, max(50, temperatureCeilingC))
        configuration.minimumShare = Double(min(max(minimumSharePercent, 1), 50)) / 100
        configuration.startShare = max(configuration.startShare, configuration.minimumShare)
        return configuration
    }
}

@MainActor @Observable
final class StealthModeController {
    static let shared = StealthModeController()

    enum Phase: Equatable {
        case off
        case waitingForSchedule
        /// Active, but no Kernfield calculation is running.
        case idle
        case throttling
    }

    let settings: StealthModeSettings
    private(set) var phase: Phase = .off
    private(set) var lastSample: StealthSensorSample?
    private(set) var regulator: StealthRegulator?
    /// What the throttle currently enforces, for the settings view.
    private(set) var appliedLimitText = ""

    static let tickInterval: Duration = .seconds(10)

    private weak var model: WorkbenchModel?
    private var loopTask: Task<Void, Never>?
    private let sensors = StealthSensorReader()
    private var dockerThrottle: DockerStealthThrottle?
    private var multipassThrottle: MultipassStealthThrottle?
    private var throttleKey: String?
    private var lastWindowActive = false
    private var isTerminating = false

    init(settings: StealthModeSettings? = nil) {
        self.settings = settings ?? StealthModeSettings()
    }

    /// Connects to the workbench and starts the loop. A throttle left behind by
    /// a crash or force quit is undone first.
    func attach(_ model: WorkbenchModel) {
        self.model = model
        guard loopTask == nil else { return }
        loopTask = Task { [weak self] in
            await self?.recoverPendingRestore()
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: Self.tickInterval)
            }
        }
    }

    /// Lifts every throttle before Kernfield quits, so no solver is left paused
    /// or capped in the background.
    func restoreForTermination() async {
        isTerminating = true
        loopTask?.cancel()
        loopTask = nil
        await releaseThrottle()
        phase = .off
    }

    /// Re-evaluates at once, e.g. after the user changed the mode.
    func refreshNow() {
        Task { await tick() }
    }

    private var tickInFlight = false

    private func tick() async {
        guard !tickInFlight, !isTerminating else { return }
        tickInFlight = true
        defer { tickInFlight = false }

        let windowActive = settings.isActive(at: Date())
        if !windowActive {
            await releaseThrottle()
            regulator = nil
            lastWindowActive = false
            phase = settings.mode == .off ? .off : .waitingForSchedule
            return
        }
        if !lastWindowActive || regulator?.configuration != settings.regulatorConfiguration {
            regulator = StealthRegulator(configuration: settings.regulatorConfiguration)
        }
        lastWindowActive = true

        let reader = sensors
        let sample = await Task.detached { reader.sample() }.value
        lastSample = sample
        guard !isTerminating else { return }

        guard let model, model.isSimulationRunning || model.isFEMSimulationRunning || model.isComputeBusy else {
            // Nothing of Kernfield's is computing; the regulator keeps what it
            // learned for the next calculation in this window.
            await releaseThrottle()
            phase = .idle
            return
        }

        regulator?.update(with: sample)
        let share = regulator?.share ?? settings.regulatorConfiguration.startShare
        await apply(share: share, computeSettings: model.computeSettings)
        if isTerminating { await releaseThrottle(); return }
        phase = .throttling
    }

    private func apply(share: Double, computeSettings: ComputeSettings) async {
        let provider = computeSettings.provider
        let key = provider.usesDocker
            ? "docker|\(provider.dockerContext)|\(KernfieldToolchainManager.container)"
            : "multipass|\(computeSettings.vmName)"
        if key != throttleKey {
            await releaseThrottle()
            throttleKey = key
        }
        if provider.usesDocker {
            guard let docker = DockerExecutable.resolve()?.path else { appliedLimitText = ""; return }
            let throttle = dockerThrottle ?? DockerStealthThrottle(
                docker: docker, context: provider.dockerContext, container: KernfieldToolchainManager.container)
            dockerThrottle = throttle
            if let record = await throttle.apply(share: share) { settings.pendingRestore = record }
            appliedLimitText = throttle.appliedCPULimit.map { L("CPU quota \(StealthThrottlePlan.cpuArgument($0)) CPUs") } ?? ""
        } else {
            guard let multipass = MultipassExecutable.resolve() else { appliedLimitText = ""; return }
            let throttle = multipassThrottle ?? MultipassStealthThrottle(multipass: multipass, vmName: computeSettings.vmName)
            multipassThrottle = throttle
            if let record = throttle.apply(share: share) { settings.pendingRestore = record }
            let phases = StealthThrottlePlan.dutyCycle(share: share, period: MultipassStealthThrottle.period)
            appliedLimitText = L("Runs \(Int(phases.run.rounded())) s, pauses \(Int(phases.pause.rounded())) s")
        }
    }

    private func releaseThrottle() async {
        if let dockerThrottle { await dockerThrottle.restore() }
        if let multipassThrottle { await multipassThrottle.restore() }
        dockerThrottle = nil
        multipassThrottle = nil
        throttleKey = nil
        appliedLimitText = ""
        settings.pendingRestore = nil
    }

    private func recoverPendingRestore() async {
        guard let record = settings.pendingRestore else { return }
        switch record.kind {
        case .docker:
            if let docker = DockerExecutable.resolve()?.path, let container = record.container {
                await DockerStealthThrottle.restore(
                    docker: docker, context: record.target, container: container,
                    originalNanoCPUs: record.originalNanoCPUs ?? 0, engineCPUs: record.engineCPUs ?? 1)
            }
        case .multipass:
            // `multipass exec` would boot a stopped VM; a stopped VM has no
            // paused processes, so only a running one is resumed.
            if let multipass = MultipassExecutable.resolve() {
                let info = await StealthCommandRunner.run(multipass, ["info", record.target, "--format", "csv"])
                if info.exitCode == 0, info.output.contains("Running") {
                    await MultipassStealthThrottle.resume(multipass: multipass, vmName: record.target)
                }
            }
        }
        settings.pendingRestore = nil
    }
}
