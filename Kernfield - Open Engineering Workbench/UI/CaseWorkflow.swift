//
//  CaseWorkflow.swift
//  Kernfield - Open Engineering Workbench
//
//  Shared building blocks for the step-by-step "build your case" layout that
//  started in CFD: a status-aware step bar, a pinned and collapsible preview
//  above every step, per-step input checks, a uniform back/continue footer
//  and subtle direction-aware transitions between steps. Modules provide the
//  step model, the preview content and the page content.
//

import SwiftUI

// MARK: - Model

/// Status shown on a step in the step bar.
enum CaseStepStatus: Equatable, Sendable {
    /// Nothing entered yet or not reached.
    case pending
    /// Inputs of the step are complete.
    case done
    /// Usable, but at least one input deserves a look.
    case warning
    /// The step has an error that blocks later steps.
    case blocked
}

/// One checked input of a workflow step (pass / warning / fail).
struct CaseStepCheck: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable { case pass, warning, fail }
    var id: String
    var title: String
    var detail: String
    var state: State
    /// Input anchor (see `caseInputAnchor(_:)`) the launch summary jumps to; defaults to `id`.
    var focus: String? = nil

    var focusAnchor: String { focus ?? id }

    /// Worst-of status for a list of checks; empty lists are `.pending`.
    static func status(of checks: [CaseStepCheck]) -> CaseStepStatus {
        if checks.isEmpty { return .pending }
        if checks.contains(where: { $0.state == .fail }) { return .blocked }
        if checks.contains(where: { $0.state == .warning }) { return .warning }
        return .done
    }
}

/// A step of a module's case workflow.
protocol CaseWorkflowStep: Hashable, Identifiable {
    /// Zero-based position in the workflow.
    var stepIndex: Int { get }
    var stepTitle: String { get }
    var stepSystemImage: String { get }
}

extension CaseStepStatus {
    var tint: Color {
        switch self {
        case .pending: return .secondary
        case .done: return .green
        case .warning: return .orange
        case .blocked: return .red
        }
    }

    var systemImage: String? {
        switch self {
        case .pending: return nil
        case .done: return "checkmark"
        case .warning: return "exclamationmark"
        case .blocked: return "xmark"
        }
    }

    var accessibilityText: String {
        switch self {
        case .pending: return L("open")
        case .done: return L("complete")
        case .warning: return L("check inputs")
        case .blocked: return L("blocked")
        }
    }
}

// MARK: - Motion

/// Shared timing so all modules move the same way.
enum CaseWorkflowMotion {
    static let step = Animation.spring(response: 0.38, dampingFraction: 0.88)
    static let panel = Animation.easeInOut(duration: 0.2)

    /// Slide-in from the travel direction plus fade; plain fade with Reduce Motion.
    static func pageTransition(forward: Bool, reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .offset(x: forward ? 36 : -36).combined(with: .opacity),
            removal: .offset(x: forward ? -24 : 24).combined(with: .opacity)
        )
    }
}

// MARK: - Step bar

/// Numbered, status-aware step bar. Completed steps show their status mark
/// in the disc; the selected step is filled with the accent colour.
struct CaseWorkflowStepBar<Step: CaseWorkflowStep>: View {
    let steps: [Step]
    let selection: Step
    var status: (Step) -> CaseStepStatus = { _ in .pending }
    let onSelect: (Step) -> Void

    var body: some View {
        StepBarLayout(count: steps.count) { compact in
            ForEach(steps) { step in
                StepBarItem(
                    number: step.stepIndex + 1,
                    title: step.stepTitle,
                    status: status(step),
                    isSelected: step == selection,
                    isCompact: compact && step != selection,
                    accessibilityIdentifier: "workflow.step.\(step.stepIndex)"
                ) { onSelect(step) }
                if step.id != steps.last?.id {
                    StepBarSeparator()
                }
            }
        }
    }
}

// MARK: - Pinned preview

/// Collapsible panel pinned above the step content. The header carries a
/// title and an optional accessory (progress, view options); the content is
/// typically a 3D viewport sized to about a third of the module height.
struct CaseWorkflowPreviewPanel<Accessory: View, Content: View>: View {
    var title: String
    var systemImage: String
    /// `@AppStorage` key so each module remembers its own expanded state.
    var storageKey: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    @AppStorage private var isExpanded: Bool

    init(title: String, systemImage: String, storageKey: String,
         @ViewBuilder accessory: @escaping () -> Accessory,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.storageKey = storageKey
        self.accessory = accessory
        self.content = content
        _isExpanded = AppStorage(wrappedValue: true, storageKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    titleLabel
                    Spacer(minLength: 8)
                    accessory()
                    collapseButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        titleLabel
                        Spacer(minLength: 8)
                        collapseButton
                    }
                    ScrollView(.horizontal, showsIndicators: false) { accessory() }
                }
            }
            if isExpanded {
                content()
                    .frame(maxWidth: .infinity)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .clipped()
    }

    private var titleLabel: some View {
        Label(title, systemImage: systemImage)
            .font(.headline)
            .lineLimit(1)
            .contentTransition(.opacity)
            .animation(CaseWorkflowMotion.panel, value: title)
    }

    private var collapseButton: some View {
        Button {
            withAnimation(CaseWorkflowMotion.panel) { isExpanded.toggle() }
        } label: {
            Image(systemName: "chevron.up")
                .rotationEffect(.degrees(isExpanded ? 0 : 180))
        }
        .buttonStyle(.borderless)
        .help(isExpanded ? L("Hide preview") : L("Show preview"))
        .accessibilityLabel(isExpanded ? L("Hide preview") : L("Show preview"))
    }
}

/// Small rounded hint / call-to-action shown in an empty preview.
struct CaseWorkflowPreviewPlaceholder: View {
    var text: String
    var systemImage = "cube.transparent"
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.secondary.opacity(0.06)))
    }
}

/// Floating capsule label over a preview viewport (e.g. "Pick mode").
struct CaseWorkflowPreviewBadge: View {
    var text: String
    var systemImage: String
    var tint: Color = .secondary

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.regularMaterial, in: Capsule())
    }
}

// MARK: - Checks & footer

/// Visible input check of one step.
struct CaseStepChecklist: View {
    var title: String = L("Step check")
    let checks: [CaseStepCheck]

    var body: some View {
        if !checks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: CaseStepCheck.status(of: checks) == .done ? "checkmark.seal" : "list.bullet.clipboard")
                    Text(title)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                ForEach(checks) { check in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: icon(check.state))
                            .foregroundStyle(color(check.state))
                            .contentTransition(.symbolEffect(.replace))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(check.title).font(.caption.weight(.semibold))
                            Text(check.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(color(worstState).opacity(0.07))
            )
            .animation(CaseWorkflowMotion.panel, value: checks)
        }
    }

    private var worstState: CaseStepCheck.State {
        if checks.contains(where: { $0.state == .fail }) { return .fail }
        if checks.contains(where: { $0.state == .warning }) { return .warning }
        return .pass
    }

    private func icon(_ state: CaseStepCheck.State) -> String {
        switch state {
        case .pass: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        }
    }

    private func color(_ state: CaseStepCheck.State) -> Color {
        switch state {
        case .pass: return .green
        case .warning: return .orange
        case .fail: return .red
        }
    }
}

/// Back / continue buttons at the bottom of every step.
struct CaseStepFooter: View {
    var previousTitle: String?
    var nextTitle: String?
    var canContinue = true
    var hint: String?
    var onBack: () -> Void = {}
    var onNext: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            if let previousTitle {
                Button(L("Back to \(previousTitle)"), systemImage: "chevron.left", action: onBack)
                    .accessibilityIdentifier("workflow.back")
            }
            Spacer()
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .transition(.opacity)
            }
            if let nextTitle {
                Button(action: onNext) {
                    Label(L("Continue to \(nextTitle)"), systemImage: "chevron.right")
                        .labelStyle(TrailingIconLabelStyle())
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canContinue)
                .accessibilityIdentifier("workflow.continue")
            }
        }
        .animation(CaseWorkflowMotion.panel, value: hint)
        .animation(CaseWorkflowMotion.panel, value: canContinue)
    }
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon
        }
    }
}

// MARK: - Scaffold

/// Footer state a module reports for the current step.
struct CaseStepFooterState: Equatable {
    var canContinue = true
    var hint: String?
}

/// Complete module layout: header, step bar, pinned preview, scrollable step
/// content with transitions, and the shared footer. Navigation through the
/// bar or the footer animates in the travel direction; step changes made
/// elsewhere (e.g. the model jumping to Solve after meshing) fade in.
struct CaseWorkflowScaffold<Step: CaseWorkflowStep, Header: View, Preview: View, Content: View>: View {
    let steps: [Step]
    @Binding var selection: Step
    var status: (Step) -> CaseStepStatus
    var footer: (Step) -> CaseStepFooterState
    /// Called before navigating with the bar or footer (e.g. to persist settings or cancel pick modes).
    var willNavigate: (Step, Step) -> Void = { _, _ in }
    /// Per-step input checks; feed the launch summary on `launchStep`.
    var checks: (Step) -> [CaseStepCheck] = { _ in [] }
    /// Step that starts the computation. Its page opens with a summary of the
    /// case and every missing input of the earlier steps, each with a jump.
    var launchStep: Step? = nil
    /// Key facts of the case shown in the launch summary.
    var launchSummary: () -> [CaseLaunchSummaryItem<Step>] = { [] }
    /// Handles anchors whose input lives outside this module (e.g. "app.fem"
    /// opens the FEM module). Return `true` when handled.
    var openExternalInput: (String) -> Bool = { _ in false }
    @ViewBuilder var header: () -> Header
    /// Receives the height available to the module so the preview can size itself.
    @ViewBuilder var preview: (CGFloat) -> Preview
    @ViewBuilder var content: (Step) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var movesForward = true
    @State private var focusRequest: CaseInputFocusRequest?
    @State private var highlightedInput: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header()
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 12)

            CaseWorkflowStepBar(steps: steps, selection: selection, status: status) { navigate(to: $0) }
                .padding(.horizontal, 28)
                .padding(.bottom, 14)

            Divider()

            GeometryReader { proxy in
                VStack(spacing: 0) {
                    preview(proxy.size.height)
                        .frame(maxWidth: 960, alignment: .leading)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Divider()

                    ScrollViewReader { scroller in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                Color.clear.frame(height: 0).id(Self.topAnchor)
                                ZStack(alignment: .topLeading) {
                                    page(for: selection)
                                        .id(selection)
                                        .transition(CaseWorkflowMotion.pageTransition(forward: movesForward, reduceMotion: reduceMotion))
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                            .padding(28)
                            .frame(maxWidth: 960, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .onChange(of: selection) { _, _ in
                            scroller.scrollTo(Self.topAnchor, anchor: .top)
                        }
                        .onChange(of: focusRequest) { _, request in
                            guard let request else { return }
                            Task { @MainActor in
                                // Let the incoming page lay out before scrolling to its input.
                                try? await Task.sleep(for: .milliseconds(reduceMotion ? 60 : 260))
                                withAnimation(CaseWorkflowMotion.panel) {
                                    scroller.scrollTo(CaseInputAnchor.viewID(request.anchor), anchor: .center)
                                    highlightedInput = request.anchor
                                }
                                try? await Task.sleep(for: .seconds(1.8))
                                guard focusRequest == request else { return }
                                withAnimation(.easeOut(duration: 0.4)) { highlightedInput = nil }
                                focusRequest = nil
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.caseHighlightedInput, highlightedInput)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : CaseWorkflowMotion.step, value: selection)
    }

    private static var topAnchor: String { "case-workflow-top" }

    @ViewBuilder
    private func page(for step: Step) -> some View {
        let state = footer(step)
        let index = steps.firstIndex(of: step)
        let previous = index.flatMap { $0 > 0 ? steps[$0 - 1] : nil }
        let next = index.flatMap { $0 + 1 < steps.count ? steps[$0 + 1] : nil }
        VStack(alignment: .leading, spacing: 16) {
            if let launchStep, step == launchStep {
                CaseLaunchSummaryCard(
                    readiness: CaseLaunchReadiness(steps: steps, launchStep: launchStep, checks: checks),
                    items: launchSummary(),
                    onJump: { target, anchor in jump(to: target, anchor: anchor) }
                )
            }
            content(step)
            Divider().padding(.top, 4)
            CaseStepFooter(
                previousTitle: previous?.stepTitle,
                nextTitle: next?.stepTitle,
                canContinue: state.canContinue,
                hint: state.hint,
                onBack: { if let previous { navigate(to: previous) } },
                onNext: { if let next { navigate(to: next) } }
            )
        }
    }

    /// Opens `step` and scrolls to (and briefly highlights) the tagged input.
    private func jump(to step: Step, anchor: String?) {
        if let anchor, openExternalInput(anchor) { return }
        if let anchor { focusRequest = CaseInputFocusRequest(anchor: anchor) }
        navigate(to: step)
    }

    private func navigate(to step: Step) {
        guard step != selection else { return }
        willNavigate(selection, step)
        movesForward = step.stepIndex > selection.stepIndex
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : CaseWorkflowMotion.step) {
            selection = step
        }
    }
}

// MARK: - Simple mode choices

extension WorkbenchExperienceLevel {
    /// Basic mode replaces detailed fields with a few large, described choices.
    var usesSimpleChoices: Bool { self == .basic }
}

/// One large, described choice ("Static strength", "Aluminium", "Medium mesh").
struct CaseChoiceOption<Value: Hashable>: Identifiable {
    var value: Value
    var title: String
    var detail: String
    var systemImage: String
    /// Unavailable options stay visible (so the roadmap is clear) but cannot be picked.
    var isAvailable = true
    /// Small capsule such as "Recommended" or "In preparation".
    var badge: String?

    var id: Value { value }
}

/// Card look shared by choice and action tiles.
struct CaseChoiceTile: View {
    var title: String
    var detail: String
    var systemImage: String
    var isSelected = false
    var isAvailable = true
    var badge: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill((isSelected ? Color.accentColor : Color.secondary).opacity(0.12))
                )
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let badge {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.secondary.opacity(0.15)))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.35))
                .contentTransition(.symbolEffect(.replace))
                .opacity(isAvailable ? 1 : 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: isSelected ? 2 : 1)
        )
        .opacity(isAvailable ? 1 : 0.5)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(CaseWorkflowMotion.panel, value: isSelected)
    }
}

/// Grid of large single-choice buttons with a visible selection.
struct CaseChoiceGrid<Value: Hashable>: View {
    var title: String?
    let options: [CaseChoiceOption<Value>]
    @Binding var selection: Value?
    var minimumWidth: CGFloat = 220

    init(title: String? = nil, options: [CaseChoiceOption<Value>], selection: Binding<Value?>, minimumWidth: CGFloat = 220) {
        self.title = title
        self.options = options
        _selection = selection
        self.minimumWidth = minimumWidth
    }

    init(title: String? = nil, options: [CaseChoiceOption<Value>], selection: Binding<Value>, minimumWidth: CGFloat = 220) {
        self.init(
            title: title,
            options: options,
            selection: Binding<Value?>(get: { selection.wrappedValue }, set: { if let value = $0 { selection.wrappedValue = value } }),
            minimumWidth: minimumWidth
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.title3.weight(.semibold))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                ForEach(options) { option in
                    let selected = option.value == selection
                    Button {
                        withAnimation(CaseWorkflowMotion.panel) { selection = option.value }
                    } label: {
                        CaseChoiceTile(title: option.title, detail: option.detail, systemImage: option.systemImage,
                                       isSelected: selected, isAvailable: option.isAvailable, badge: option.badge)
                    }
                    .buttonStyle(.plain)
                    .disabled(!option.isAvailable)
                    .accessibilityLabel(Text(verbatim: "\(option.title). \(option.detail)"))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("choice.\(option.title)")
                }
            }
        }
    }
}

/// Large button that starts an action (e.g. "Fix a face") in the tile look.
struct CaseActionTile: View {
    var title: String
    var detail: String
    var systemImage: String
    var isActive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CaseChoiceTile(title: title, detail: detail, systemImage: systemImage, isSelected: isActive)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(title). \(detail)"))
    }
}

/// Note shown in basic mode: defaults are used, all settings stay one click away.
/// Hint in basic mode. The level itself is switched with the traffic light
/// in the window toolbar (`ExperienceLevelToolbarButton`), so the note no
/// longer carries its own "show all settings" button; `onShowAll` is kept
/// for source compatibility and ignored.
struct CaseSimpleModeNote: View {
    var text: String = L("Simple mode: sensible defaults are used for everything not shown here. More settings: switch the traffic light in the toolbar to yellow or red.")
    var onShowAll: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wand.and.stars")
                .foregroundStyle(Color.accentColor)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.06)))
    }
}

// MARK: - Launch summary

/// One fact of the case shown before the start ("Material: Aluminium"),
/// with the step where it is changed.
struct CaseLaunchSummaryItem<Step: CaseWorkflowStep>: Identifiable {
    var id: String
    var title: String
    var value: String
    var systemImage: String
    var step: Step
    /// Input to jump to when the item is clicked (see `caseInputAnchor(_:)`).
    var anchor: String?
}

/// A failed or doubtful input of a step before the launch step.
struct CaseLaunchIssue<Step: CaseWorkflowStep>: Identifiable {
    var step: Step
    var check: CaseStepCheck

    var id: String { "\(step.stepIndex).\(check.id)" }
}

/// Everything that still blocks the start, collected from the steps before
/// the launch step in workflow order (each check id once). Pure, so it can be unit-tested.
struct CaseLaunchReadiness<Step: CaseWorkflowStep> {
    var missing: [CaseLaunchIssue<Step>]
    var warnings: [CaseLaunchIssue<Step>]

    init(missing: [CaseLaunchIssue<Step>] = [], warnings: [CaseLaunchIssue<Step>] = []) {
        self.missing = missing
        self.warnings = warnings
    }

    init(steps: [Step], launchStep: Step, checks: (Step) -> [CaseStepCheck]) {
        var missing: [CaseLaunchIssue<Step>] = []
        var warnings: [CaseLaunchIssue<Step>] = []
        var seen = Set<String>()
        for step in steps.sorted(by: { $0.stepIndex < $1.stepIndex }) where step.stepIndex < launchStep.stepIndex {
            // A check repeated on later steps is listed once, at the first step that shows it.
            for check in checks(step) where seen.insert(check.id).inserted {
                switch check.state {
                case .fail: missing.append(CaseLaunchIssue(step: step, check: check))
                case .warning: warnings.append(CaseLaunchIssue(step: step, check: check))
                case .pass: break
                }
            }
        }
        self.init(missing: missing, warnings: warnings)
    }

    var isReady: Bool { missing.isEmpty }

    /// First input to fix, used by the "Fix next" shortcut.
    var nextIssue: CaseLaunchIssue<Step>? { missing.first ?? warnings.first }

    var status: CaseStepStatus {
        if !missing.isEmpty { return .blocked }
        if !warnings.isEmpty { return .warning }
        return .done
    }

    var headline: String {
        switch (missing.count, warnings.count) {
        case (0, 0): return L("Ready to start")
        case (0, let warnings): return warnings == 1 ? L("Ready to start – 1 point worth checking")
                                                     : L("Ready to start – \(warnings) points worth checking")
        case (1, _): return L("1 input is missing before the start")
        case (let missing, _): return L("\(missing) inputs are missing before the start")
        }
    }

    var subtitle: String {
        isReady ? L("Check the summary below, then start the run.")
                : L("Click an entry to go straight to the input.")
    }
}

/// Request to scroll to and highlight one tagged input after a jump.
struct CaseInputFocusRequest: Equatable {
    var anchor: String
    var token = UUID()
}

enum CaseInputAnchor {
    static func viewID(_ anchor: String) -> String { "case-input.\(anchor)" }
}

private struct CaseHighlightedInputKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// Input anchor the scaffold currently highlights after a jump.
    var caseHighlightedInput: String? {
        get { self[CaseHighlightedInputKey.self] }
        set { self[CaseHighlightedInputKey.self] = newValue }
    }
}

private struct CaseInputAnchorModifier: ViewModifier {
    var anchor: String
    @Environment(\.caseHighlightedInput) private var highlighted

    func body(content: Content) -> some View {
        content
            .id(CaseInputAnchor.viewID(anchor))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(-4)
                    .opacity(highlighted == anchor ? 1 : 0)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// Marks an input so the launch summary can scroll to and highlight it.
    /// Use the id of the `CaseStepCheck` that judges this input.
    func caseInputAnchor(_ anchor: String) -> some View {
        modifier(CaseInputAnchorModifier(anchor: anchor))
    }
}

/// Summary at the top of the launch step: overall readiness, missing inputs
/// with a jump to each, and the key facts of the case.
struct CaseLaunchSummaryCard<Step: CaseWorkflowStep>: View {
    let readiness: CaseLaunchReadiness<Step>
    let items: [CaseLaunchSummaryItem<Step>]
    let onJump: (Step, String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: headlineIcon)
                    .font(.title2)
                    .foregroundStyle(readiness.status.tint)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    Text(readiness.headline).font(.headline)
                    Text(readiness.subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if let next = readiness.missing.first {
                    Button(L("Fix next"), systemImage: "arrow.uturn.backward") {
                        onJump(next.step, next.check.focusAnchor)
                    }
                    .buttonStyle(.borderedProminent)
                    .help(L("Go to \(next.step.stepTitle): \(next.check.title)"))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if !readiness.missing.isEmpty || !readiness.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(readiness.missing) { issueRow($0, state: .fail) }
                    ForEach(readiness.warnings) { issueRow($0, state: .warning) }
                }
            }

            if !items.isEmpty {
                Text(L("Your case"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 8, alignment: .top)],
                          alignment: .leading, spacing: 8) {
                    ForEach(items) { item in summaryCell(item) }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(readiness.status.tint.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(readiness.status.tint.opacity(0.35), lineWidth: 1)
        )
        .animation(CaseWorkflowMotion.panel, value: readiness.missing.map(\.id))
        .animation(CaseWorkflowMotion.panel, value: readiness.warnings.map(\.id))
    }

    private var headlineIcon: String {
        switch readiness.status {
        case .blocked: return "exclamationmark.octagon.fill"
        case .warning: return "checkmark.circle.badge.questionmark"
        default: return "checkmark.circle.fill"
        }
    }

    private func issueRow(_ issue: CaseLaunchIssue<Step>, state: CaseStepCheck.State) -> some View {
        Button {
            onJump(issue.step, issue.check.focusAnchor)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: state == .fail ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(state == .fail ? Color.red : Color.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "\(issue.step.stepTitle) · \(issue.check.title)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(issue.check.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Label(L("Go to input"), systemImage: "chevron.right")
                    .labelStyle(TrailingIconLabelStyle())
                    .font(.callout)
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.secondary.opacity(0.06)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(issue.step.stepTitle), \(issue.check.title): \(issue.check.detail)"))
        .accessibilityHint(L("Go to input"))
    }

    private func summaryCell(_ item: CaseLaunchSummaryItem<Step>) -> some View {
        Button {
            onJump(item.step, item.anchor)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.systemImage)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.caption).foregroundStyle(.secondary)
                    Text(item.value)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                Image(systemName: "pencil")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.secondary.opacity(0.05)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(L("Change in \(item.step.stepTitle)"))
        .accessibilityLabel(Text(verbatim: "\(item.title): \(item.value)"))
        .accessibilityHint(L("Change in \(item.step.stepTitle)"))
    }
}

/// Anchors for inputs that live outside the current module; `CaseStepCheck.focus`
/// uses them so the launch summary opens the right sidebar item.
enum CaseExternalInput {
    static let geometry = "app.geometry"
    static let materials = "app.materials"
    static let fem = "app.fem"

    static func sidebarItem(for anchor: String) -> SidebarItem? {
        switch anchor {
        case geometry: return .geometry
        case materials: return .materials
        case fem: return .module("fem.calculix")
        default: return nil
        }
    }
}

extension WorkbenchModel {
    /// Opens the sidebar item that holds an external input; `false` for in-module anchors.
    func openCaseInputOutsideModule(_ anchor: String) -> Bool {
        guard let item = CaseExternalInput.sidebarItem(for: anchor) else { return false }
        selection = item
        return true
    }
}
