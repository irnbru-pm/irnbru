import AppKit

/// Lets the surrounding tool page handle vertical gestures until the table overflows.
@MainActor class CredentialTableScrollView: NSScrollView {
    private lazy var tableHeight = heightAnchor.constraint(equalToConstant: 0)

    func configure(table: NSTableView) {
        borderType = .bezelBorder
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsEmptySelection = false
        table.style = .fullWidth
        table.rowSizeStyle = .custom
        table.rowHeight = 24
        table.intercellSpacing.height = 0
        documentView = table
        updateRowCount()
        tableHeight.isActive = true
    }

    func reloadData(selecting row: Int = 0) {
        guard let table = documentView as? NSTableView else { return }
        table.reloadData()
        if table.numberOfRows > 0 {
            let index = min(row, table.numberOfRows - 1)
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        updateRowCount()
    }

    private func updateRowCount() {
        guard let table = documentView as? NSTableView else { return }
        let count = table.numberOfRows
        hasVerticalScroller = count > 6
        verticalScrollElasticity = count > 6 ? .automatic : .none
        let rowsHeight = CGFloat(min(6, max(3, count))) * table.rowHeight
        let content = NSSize(width: 0, height: rowsHeight + (table.headerView?.frame.height ?? 0))
        tableHeight.constant = Self.frameSize(forContentSize: content, horizontalScrollerClass: nil,
            verticalScrollerClass: nil, borderType: borderType, controlSize: .regular, scrollerStyle: scrollerStyle).height
    }

    override func scrollWheel(with event: NSEvent) {
        let horizontal = hasHorizontalScroller && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        if !horizontal, !hasVerticalScroller, let page = superview?.enclosingScrollView {
            page.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
