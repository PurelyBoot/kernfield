//
//  CommandPaletteView.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SwiftUI

/// Spotlight-like ⌘K overlay: type to filter, ↑/↓ to choose, Return to run,
/// Esc or a click outside to close.
struct CommandPaletteView: View {
    @Bindable var model: WorkbenchModel
    @Bindable var state: CommandPaletteState
    let context: PaletteContext
    var recents = PaletteRecents()
    @FocusState private var searchFocused: Bool

    private var results: [PaletteCommand] {
        PaletteFuzzyMatcher.rank(
            CommandPaletteRegistry.commands(for: model, context: context),
            query: state.query, recents: recents.ids
        )
    }

    var body: some View {
        let results = results
        let selected = min(max(state.selectedIndex, 0), max(results.count - 1, 0))
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { state.isPresented = false }
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                searchField(results: results, selected: selected)
                Divider()
                resultList(results: results, selected: selected)
            }
            .frame(width: 600)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
            .padding(.top, 70)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Command palette")
            .accessibilityAddTraits(.isModal)
        }
        .onAppear { searchFocused = true }
        .onChange(of: state.query) { _, _ in state.selectedIndex = 0 }
    }

    private func searchField(results: [PaletteCommand], selected: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search commands", text: $state.query)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($searchFocused)
                .accessibilityLabel("Search commands")
                .accessibilityValue(L("\(results.count) results"))
                .onSubmit { run(results.indices.contains(selected) ? results[selected] : nil) }
                .onKeyPress(.downArrow) { move(1, count: results.count); return .handled }
                .onKeyPress(.upArrow) { move(-1, count: results.count); return .handled }
                .onKeyPress(.escape) { state.isPresented = false; return .handled }
            Text(verbatim: "esc")
                .font(.caption.monospaced())
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func resultList(results: [PaletteCommand], selected: Int) -> some View {
        if results.isEmpty {
            Text("No matching commands")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, command in
                            row(command, isSelected: index == selected)
                                .id(command.id)
                                .onHover { inside in if inside { state.selectedIndex = index } }
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 380)
                .onChange(of: selected) { _, index in
                    guard results.indices.contains(index) else { return }
                    proxy.scrollTo(results[index].id)
                }
            }
        }
    }

    private func row(_ command: PaletteCommand, isSelected: Bool) -> some View {
        Button {
            run(command)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: command.systemImage)
                    .frame(width: 22)
                    .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: command.title)
                        .lineLimit(1)
                    if !command.subtitle.isEmpty {
                        Text(verbatim: command.subtitle)
                            .font(.caption)
                            .lineLimit(1)
                            .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                    }
                }
                Spacer(minLength: 8)
                if let shortcut = command.shortcut {
                    Text(verbatim: shortcut)
                        .font(.callout.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                        .foregroundStyle(isSelected ? Color.white : Color.secondary)
                }
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(command.isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!command.isEnabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(command.title)
        .accessibilityValue(command.subtitle)
        .accessibilityHint(command.shortcut.map { L("Shortcut \($0)") } ?? "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        state.selectedIndex = (min(max(state.selectedIndex, 0), count - 1) + delta + count) % count
    }

    private func run(_ command: PaletteCommand?) {
        guard let command, command.isEnabled else {
            NSSound.beep()
            return
        }
        recents.record(command.id)
        state.isPresented = false
        // Run after the overlay is gone so sheets and panels present normally.
        DispatchQueue.main.async { command.perform() }
    }
}
