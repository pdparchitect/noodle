// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import NoodleCore
import WinUI

/// A message's words as the pane shows them: its prose as markdown, its tables as tables, and a long message folded to
/// its first lines with Show More, as LongTextPolicy folds one on the Mac.
@MainActor enum MessageBody {
    static let layout = MessageTextLayout.paragraphs

    /// The height a folded message keeps, about eight lines.
    static let foldedHeight = 170.0

    /// `save` saves a table as a CSV file wherever the person chooses.
    static func element(_ body: String, mentions: [ShownMention] = [], open: (@MainActor (ShownMention, FrameworkElement) -> Void)? = nil,
                        decorate: ((Int, FrameworkElement, StackPanel) -> Void)? = nil,
                        save: @escaping (MessageTable) -> Void) -> FrameworkElement {
        let panel = StackPanel()
        panel.spacing = 8
        for (index, segment) in MessageSegment.split(body, layout: layout).enumerated() {
            let element: FrameworkElement
            switch segment {
            case .text(let text): element = MessageText.element(text, mentions: mentions, open: open)
            case .table(let table): element = TableView.element(table, save: save)
            }
            panel.children.append(element)
            decorate?(index, element, panel)
        }
        guard LongTextPolicy.foldsMessage(body) else { return panel }
        let holder = Grid()
        holder.maxHeight = foldedHeight
        holder.children.append(panel)
        let more = Button()
        more.content = "Show More"
        // The button from the event and the text held strongly: a weak reference to a control's Swift wrapper is gone
        // once this returns, though the control lives on.
        more.click.addHandler { [holder] sender, _ in
            guard let more = sender as? Button else { return }
            let folded = holder.maxHeight < .infinity
            holder.maxHeight = folded ? .infinity : foldedHeight
            more.content = folded ? "Show Less" : "Show More"
        }
        let outer = StackPanel()
        outer.children.append(holder)
        outer.children.append(more)
        return outer
    }
}

/// A markdown table as a grid of cells, header first, wide ones scrolling sideways. A long table shows its first rows
/// until Show All; its context menu copies it as CSV or saves it as a file.
@MainActor enum TableView {
    static func element(_ table: MessageTable, save: @escaping (MessageTable) -> Void) -> FrameworkElement {
        let holder = Grid()
        func show(all: Bool) {
            holder.children.clear()
            let rows = all || !table.folds ? table.rows.count : MessageTable.foldedRowCount
            let grid: FrameworkElement? = Xaml.words(markup(table, rows: rows))
            holder.children.append(grid ?? MessageText.plain(table.csv))
            if rows < table.rows.count {
                let more = Button()
                more.content = "Show All \(table.rows.count) Rows"
                more.verticalAlignment = .bottom
                more.horizontalAlignment = .left
                more.click.addHandler { _, _ in MainActor.assumeIsolated { show(all: true) } }
                let stack = StackPanel()
                stack.spacing = 4
                let grid = holder.children.getAt(0)
                holder.children.clear()
                stack.children.append(grid)
                stack.children.append(more)
                holder.children.append(stack)
            }
        }
        show(all: false)
        let menu = MenuFlyout()
        let copy = MenuFlyoutItem()
        copy.text = "Copy as CSV"
        copy.click.addHandler { _, _ in Clipboard.copy(table.csv) }
        menu.items.append(copy)
        let saving = MenuFlyoutItem()
        saving.text = "Save as CSV…"
        saving.click.addHandler { _, _ in MainActor.assumeIsolated { save(table) } }
        menu.items.append(saving)
        holder.contextFlyout = menu
        return holder
    }

    static func markup(_ table: MessageTable, rows count: Int) -> String {
        let columns = table.header.count
        var cells = ""
        for (column, title) in table.header.enumerated() {
            cells += cell(title, row: 0, column: column, alignment: table.alignment(column), header: true)
        }
        for (index, row) in table.rows.prefix(count).enumerated() {
            for (column, value) in row.enumerated() where column < columns {
                cells += cell(value, row: index + 1, column: column, alignment: table.alignment(column), header: false)
            }
        }
        return """
        <ScrollViewer xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalScrollBarVisibility="Auto"
                      VerticalScrollBarVisibility="Disabled" HorizontalScrollMode="Auto" VerticalScrollMode="Disabled">
          <Grid ColumnSpacing="16" RowSpacing="6" Padding="10,8" CornerRadius="6" HorizontalAlignment="Left"
                Background="{ThemeResource SubtleFillColorSecondaryBrush}">
            <Grid.ColumnDefinitions>\(String(repeating: #"<ColumnDefinition Width="Auto"/>"#, count: columns))</Grid.ColumnDefinitions>
            <Grid.RowDefinitions>\(String(repeating: #"<RowDefinition Height="Auto"/>"#, count: count + 1))</Grid.RowDefinitions>
            \(cells)
          </Grid>
        </ScrollViewer>
        """
    }

    private static func cell(_ text: String, row: Int, column: Int, alignment: MessageTable.Alignment, header: Bool) -> String {
        let align = switch alignment {
        case .center: "Center"
        case .trailing: "Right"
        case .leading, .automatic: "Left"
        }
        let weight = header ? #" FontWeight="SemiBold""# : ""
        return #"<TextBlock Grid.Row="\#(row)" Grid.Column="\#(column)" Text="\#(MessageText.escaped(MessageTable.plainText(text)))""#
            + #" TextWrapping="Wrap" MaxWidth="320" IsTextSelectionEnabled="True" HorizontalAlignment="\#(align)"\#(weight)/>"#
    }
}
