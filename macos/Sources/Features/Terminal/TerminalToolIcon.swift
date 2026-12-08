import SwiftUI

struct TerminalToolIcon: View {
    let tool: TerminalTabActivity.Tool?

    var body: some View {
        Group {
            switch tool {
            case .npm:
                Text("npm")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            case .claude:
                Image(systemName: "sparkle")
                    .font(.system(size: 12))
            default:
                if let name = tool?.assetName, let image = NSImage(named: name) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "terminal")
                        .font(.system(size: 12))
                }
            }
        }
        .foregroundStyle(.secondary)
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }

}
