import HubLink
import SwiftUI

/// A table in Pion's and Rook's reading style, sorted by a click on a column as Noodle sorts, with Noodle's Copy and Save as CSV.
struct MarkdownTable: View {
    let table: MessageTable
    let failed: (String) -> Void
    @State private var sort: MessageTableSort?
    @State private var hovering = false

    var body: some View {
        // Rows keep their identity while sorting, or selectable cells would hold stale text.
        let order = table.rowOrder(by: sort)
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    ForEach(table.header.indices, id: \.self) { column in header(column) }
                }
                Divider()
                ForEach(order, id: \.self) { row in
                    GridRow {
                        ForEach(table.header.indices, id: \.self) { column in
                            Text(MessageMarkdownCache.render(table.rows[row][column])).font(.callout)
                        }
                    }
                }
            }
            .padding(12)
        }
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.secondary.opacity(0.2)))
        .overlay(alignment: .topTrailing) {
            if hovering { MessageTableActions(table: table.sorted(by: sort), failed: failed).padding(4) }
        }
        .onHover { hovering = $0 }
    }

    private func header(_ column: Int) -> some View {
        let active = sort?.column == column
        let name = MessageTable.plainText(table.header[column])
        return Button {
            withAnimation(.snappy(duration: 0.2)) { sort = MessageTableSort.next(after: sort, column: column) }
        } label: {
            HStack(spacing: 3) {
                Text(MessageMarkdownCache.render(table.header[column])).font(.callout.weight(.semibold))
                // Always laid out, so a column keeps its width when it becomes the sorted one.
                Image(systemName: sort?.ascending == false ? "chevron.down" : "chevron.up")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(active ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sort by \(name)")
        .accessibilityLabel("Sort by \(name)")
        .accessibilityValue(active ? (sort?.ascending == true ? "Ascending" : "Descending") : "")
    }
}
