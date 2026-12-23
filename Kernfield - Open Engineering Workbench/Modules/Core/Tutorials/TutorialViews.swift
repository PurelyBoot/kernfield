//
//  TutorialViews.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// First-launch introduction (also Help → Introduction & Tutorials).
struct WelcomeView: View {
    let model: WorkbenchModel
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    private struct Page {
        let symbol: String
        let title: String
        let text: String
    }

    private var pages: [Page] {
        [
            Page(symbol: "sparkles", title: L("Welcome to Kernfield"),
                 text: L("An open engineering workbench for the Mac. Take a part from geometry to analysis — CFD, FEM, thermal, topology optimisation, rocket engines, vehicle dynamics and gears — and keep a traceable record of what produced each result.")),
            Page(symbol: "arrow.right.circle", title: L("One workflow"),
                 text: L("Create a project, add geometry (STL, STEP, or sketch it in the CAD studio), pick a module in the sidebar and follow its steps from left to right. Every run lands in the project timeline and its exports folder.")),
            Page(symbol: "server.rack", title: L("Real solvers, managed for you"),
                 text: L("CFD and FEM run OpenFOAM and CalculiX in a small Linux environment on your Mac. Kernfield installs it, sizes it to your machine, starts it when needed and stops it when you quit.")),
            Page(symbol: "iphone.gen3", title: L("Beyond the desk"),
                 text: L("Follow runs on your phone over Tailscale, queue studies overnight, check Kernfield against reference cases and add your own tools as script modules.")),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            if page < pages.count {
                let current = pages[page]
                VStack(spacing: 16) {
                    Image(systemName: current.symbol)
                        .font(.system(size: 52, weight: .light))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text(current.title).font(.largeTitle.weight(.semibold))
                    Text(current.text)
                        .font(.title3)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 520)
                }
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
            } else {
                TutorialLibraryView(model: model) { dismiss() }
                    .padding(28)
            }
            Divider()
            HStack {
                Button("Skip") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                HStack(spacing: 6) {
                    ForEach(0...pages.count, id: \.self) { index in
                        Circle()
                            .fill(index == page ? Color.accentColor : Color.secondary.opacity(0.3))
                            .frame(width: 7, height: 7)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel(L("Page \(page + 1) of \(pages.count + 1)"))
                Spacer()
                if page > 0 {
                    Button {
                        page -= 1
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                }
                if page < pages.count {
                    Button {
                        page += 1
                    } label: {
                        Label(page == pages.count - 1 ? L("Choose a tutorial") : L("Next"), systemImage: "chevron.right")
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 720, height: 520)
    }
}

/// Tutorial cards; picking one starts the floating step panel.
struct TutorialLibraryView: View {
    let model: WorkbenchModel
    var onStart: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Tutorials").font(.title.weight(.semibold))
            Text("Each tutorial shows one step at a time in a small panel and moves on as soon as you have done it. “Show me” takes you to the right place.")
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                ForEach(TutorialCatalog.all) { tutorial in
                    Button {
                        model.startTutorial(tutorial.id)
                        onStart()
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: tutorial.systemImage)
                                .font(.title2)
                                .frame(width: 32)
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(tutorial.title).font(.headline)
                                    if TutorialCatalog.isCompleted(tutorial.id) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                            .accessibilityLabel(L("completed"))
                                    }
                                }
                                Text(tutorial.summary).font(.callout).foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                                Label(tutorial.needsCompute
                                      ? L("≈ \(tutorial.minutes) min · uses the compute environment")
                                      : L("≈ \(tutorial.minutes) min"),
                                      systemImage: "clock")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(L("Starts the tutorial"))
                }
            }
        }
    }
}

/// Floating panel with the current tutorial step.
struct TutorialPanel: View {
    let model: WorkbenchModel
    let tutorial: KernfieldTutorial
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let index = min(model.tutorialStepIndex, tutorial.steps.count - 1)
        let step = tutorial.steps[index]
        let done = step.isDone?(model) ?? false
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(tutorial.title, systemImage: tutorial.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L("Step \(index + 1) of \(tutorial.steps.count)"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button {
                    model.endTutorial(completed: false)
                } label: {
                    Label("Close tutorial", systemImage: "xmark")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(L("Close tutorial"))
            }
            ProgressView(value: Double(index + (done ? 1 : 0)), total: Double(tutorial.steps.count))
                .accessibilityHidden(true)
            HStack(spacing: 6) {
                if done {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        .accessibilityLabel(L("done"))
                }
                Text(step.title).font(.headline)
            }
            Text(step.body)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if model.isComputeBusy {
                VStack(alignment: .leading, spacing: 4) {
                    if model.computeProgress > 0 { ProgressView(value: model.computeProgress) } else { ProgressView().progressViewStyle(.linear) }
                    Text(model.computeDetail.isEmpty ? L("Computing…") : model.computeDetail)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            } else if done, let result = step.result?(model) {
                Label(result, systemImage: "equal.circle.fill")
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                if let action = step.action {
                    Button {
                        if action == .openSettings { openSettings() }
                        model.performTutorialAction(action)
                    } label: {
                        Label(step.actionTitle ?? L("Show me"), systemImage: "hand.point.right")
                    }
                }
                Spacer()
                if index > 0 {
                    Button {
                        model.moveTutorial(by: -1)
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .labelStyle(.iconOnly)
                    .help(L("Previous step"))
                }
                Button {
                    model.moveTutorial(by: 1)
                } label: {
                    Label(index == tutorial.steps.count - 1 ? L("Finish") : L("Next"),
                          systemImage: index == tutorial.steps.count - 1 ? "flag.checkered" : "chevron.right")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.08)))
        .shadow(radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Tutorial: \(tutorial.title), step \(index + 1) of \(tutorial.steps.count)"))
        .onChange(of: done) { _, isDone in
            // Move on shortly after the user has done the step themselves.
            // A step with a result, and the last one, wait for the button.
            guard isDone, step.result == nil, index < tutorial.steps.count - 1 else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                if model.tutorialStepIndex == index, model.activeTutorialID == tutorial.id {
                    model.moveTutorial(by: 1)
                }
            }
        }
    }
}
