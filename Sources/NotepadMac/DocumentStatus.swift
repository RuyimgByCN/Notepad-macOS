import AppKit
import UniformTypeIdentifiers

enum DocumentStatus {
    case saved
    case modified
    case editorReadOnly
    case fileReadOnly
    case monitoring

    var symbolName: String {
        switch self {
        case .saved: "doc.text"
        case .modified: "doc.badge.ellipsis"
        case .editorReadOnly: "lock"
        case .fileReadOnly: "lock.fill"
        case .monitoring: "eye"
        }
    }

    private var accessibilityDescription: String {
        switch self {
        case .saved: "Document"
        case .modified: "Modified document"
        case .editorReadOnly: "Read-only editor"
        case .fileReadOnly: "Read-only file"
        case .monitoring: "Monitoring file"
        }
    }

    @MainActor
    var image: NSImage {
        let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription)
        let source = symbol ?? NSWorkspace.shared.icon(for: .plainText)
        let image = (source.copy() as? NSImage) ?? source
        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = symbol != nil || source.isTemplate
        return image
    }
}

final class DocumentStatusCell: NSTableCellView {
    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyDown
        let title = NSTextField(labelWithString: "")
        title.translatesAutoresizingMaskIntoConstraints = false
        title.lineBreakMode = .byTruncatingMiddle
        addSubview(icon)
        addSubview(title)
        imageView = icon
        textField = title

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            title.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, status: DocumentStatus) {
        textField?.stringValue = title
        imageView?.image = status.image
        imageView?.setAccessibilityLabel(imageView?.image?.accessibilityDescription)
    }
}
