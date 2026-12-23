import SwiftUI

struct GridPlacementView: View {
    let model: MenuModel
    var onSelection: ((GridSelection, Int, Int, CGDirectDisplayID?) -> Void)? = nil

    @AppStorage("gridColumns") private var storedColumns = 4
    @AppStorage("gridRows") private var storedRows = 3
    @State private var selection: GridSelection?
    @State private var anchor: CGPoint?
    @State private var selectedScreenID: CGDirectDisplayID?
    @State private var keyboardColumn = 0
    @State private var keyboardRow = 0
    @State private var keyboardAnchor: CGPoint?
    @FocusState private var gridFocused: Bool
    var onCancel: (() -> Void)? = nil

    private var columns: Int { min(12, max(1, storedColumns)) }
    private var rows: Int { min(12, max(1, storedRows)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            screenOverview
                .focusable()
                .focusEffectDisabled()
                .focused($gridFocused)
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
                    moveSelection(press)
                    return .handled
                }
                .onKeyPress(.return) {
                    commitSelection()
                    return .handled
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(8)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
                .overlay {
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(Color.primary.opacity(0.08))
                }
        }
        .disabled(model.isPlacing)
        .onAppear {
            let mouse = NSEvent.mouseLocation
            selectedScreenID = model.screens.first { $0.frame.contains(mouse) }?.id ?? model.screens.first?.id
            if onSelection != nil {
                selection = GridSelection(startColumn: 0, startRow: 0, endColumn: 0, endRow: 0)
                gridFocused = true
            }
        }
        .onExitCommand {
            clearSelection()
            onCancel?()
        }
        .onChange(of: columns) { _, _ in clearSelection() }
        .onChange(of: rows) { _, _ in clearSelection() }
        .onChange(of: model.screens) { _, screens in
            if let selectedScreenID, !screens.contains(where: { $0.id == selectedScreenID }) {
                self.selectedScreenID = nil
                clearSelection()
            }
        }
    }

    private var screenOverview: some View {
        GeometryReader { geometry in
            let bounds = model.screens.reduce(CGRect.null) { $0.union($1.frame) }
            if !bounds.isNull, bounds.width > 0, bounds.height > 0 {
                let scale = min(geometry.size.width / bounds.width, geometry.size.height / bounds.height)
                let offsetX = (geometry.size.width - bounds.width * scale) / 2
                let offsetY = (geometry.size.height - bounds.height * scale) / 2
                ZStack(alignment: .topLeading) {
                    ForEach(model.screens) { screen in
                        VStack(spacing: 3) {
                            Text(screen.name)
                                .font(.caption2)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(height: 16)
                            grid(for: screen)
                        }
                        .padding(5)
                        .frame(width: screen.frame.width * scale, height: screen.frame.height * scale)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(selectedScreenID == screen.id ? Color.accentColor : Color.primary.opacity(0.2),
                                              lineWidth: selectedScreenID == screen.id ? 2 : 1)
                        }
                        // AppKit's vertical axis points up; SwiftUI's points down.
                        .position(
                            x: offsetX + (screen.frame.midX - bounds.minX) * scale,
                            y: offsetY + (bounds.maxY - screen.frame.midY) * scale
                        )
                    }
                }
            } else {
                Text("Aucun écran connecté").font(.caption)
            }
        }
    }

    private func grid(for screen: GridScreen) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width / CGFloat(columns)
            let height = geometry.size.height / CGFloat(rows)
            ZStack(alignment: .topLeading) {
                ForEach(0..<rows, id: \.self) { row in
                    ForEach(0..<columns, id: \.self) { column in
                        let selected = selectedScreenID == screen.id && (selection.map {
                            $0.columns.contains(column) && $0.rows.contains(row)
                        } ?? false)
                        Button {
                            let cell = GridSelection(
                                startColumn: column, startRow: row,
                                endColumn: column, endRow: row
                            )
                            selectedScreenID = screen.id
                            selection = cell
                            onSelection?(cell, columns, rows, screen.id)
                        } label: {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(selected ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.08))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12))
                                }
                                .frame(width: max(1, width - 5), height: max(1, height - 5))
                                .frame(width: width, height: height)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(screen.name), ligne \(row + 1), colonne \(column + 1)")
                        .accessibilityValue(selected ? "Sélectionnée" : "Non sélectionnée")
                        .position(x: (CGFloat(column) + 0.5) * width, y: (CGFloat(row) + 0.5) * height)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        gridFocused = true
                        keyboardAnchor = nil
                        selectedScreenID = screen.id
                        anchor = value.startLocation
                        select(from: value.startLocation, to: value.location, size: geometry.size)
                    }
                    .onEnded { value in
                        selectedScreenID = screen.id
                        select(from: anchor ?? value.startLocation, to: value.location, size: geometry.size)
                        anchor = nil
                        if let selection { onSelection?(selection, columns, rows, screen.id) }
                    }
            )
        }
    }

    private func select(from start: CGPoint, to end: CGPoint, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        func column(_ point: CGPoint) -> Int {
            min(columns - 1, max(0, Int(floor(point.x / size.width * CGFloat(columns)))))
        }
        func row(_ point: CGPoint) -> Int {
            min(rows - 1, max(0, Int(floor(point.y / size.height * CGFloat(rows)))))
        }
        keyboardColumn = column(end)
        keyboardRow = row(end)
        selection = GridSelection(
            startColumn: column(start), startRow: row(start),
            endColumn: column(end), endRow: row(end)
        )
    }

    private func moveSelection(_ press: KeyPress) {
        guard !model.isPlacing, !model.screens.isEmpty else { return }
        if selectedScreenID == nil { selectedScreenID = model.screens.first?.id }
        if press.modifiers.contains(.option), press.key == .leftArrow || press.key == .rightArrow {
            let current = model.screens.firstIndex { $0.id == selectedScreenID } ?? 0
            let direction = press.key == .rightArrow ? 1 : -1
            let next = (current + direction + model.screens.count) % model.screens.count
            selectedScreenID = model.screens[next].id
            clearSelection()
            selection = GridSelection(startColumn: 0, startRow: 0, endColumn: 0, endRow: 0)
            return
        }
        if selection == nil {
            keyboardColumn = 0
            keyboardRow = 0
        }
        if press.modifiers.contains(.shift) {
            if keyboardAnchor == nil {
                keyboardAnchor = CGPoint(x: keyboardColumn, y: keyboardRow)
            }
        } else {
            keyboardAnchor = nil
        }
        switch press.key {
        case .leftArrow: keyboardColumn = max(0, keyboardColumn - 1)
        case .rightArrow: keyboardColumn = min(columns - 1, keyboardColumn + 1)
        case .upArrow: keyboardRow = max(0, keyboardRow - 1)
        case .downArrow: keyboardRow = min(rows - 1, keyboardRow + 1)
        default: return
        }
        let start = keyboardAnchor ?? CGPoint(x: keyboardColumn, y: keyboardRow)
        selection = GridSelection(startColumn: Int(start.x), startRow: Int(start.y),
                                  endColumn: keyboardColumn, endRow: keyboardRow)
    }

    private func commitSelection() {
        guard let selection, !model.isPlacing, model.hasPermission else { return }
        if let onSelection {
            onSelection(selection, columns, rows, selectedScreenID)
        } else {
            Task { await model.place(selection, columns: columns, rows: rows, screenID: selectedScreenID) }
        }
    }

    private func clearSelection() {
        keyboardAnchor = nil
        keyboardColumn = 0
        keyboardRow = 0
        selection = nil
        anchor = nil
    }
}
