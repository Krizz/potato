import AppKit
import SwiftUI

@MainActor
final class AboutPanel: NSPanel {
    static let shared = AboutPanel()

    private init() {
        super.init(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "About potato"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingController(rootView: AboutView())
        // Otherwise reopening adds the title bar height below the full-size content.
        host.safeAreaRegions = []
        contentViewController = host
        center()
    }

    func show() {
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
    }
}

private struct AboutView: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let colors = [Color(red: 0.37, green: 0.92, blue: 0.83), Color(red: 0.22, green: 0.74, blue: 0.97),
                          Color(red: 0.51, green: 0.55, blue: 0.97)]
    private let mark = Bundle.main.url(forResource: "PotatoMark", withExtension: "svg").flatMap(NSImage.init(contentsOf:))

    var body: some View {
        VStack(spacing: 0) {
            if let mark {
                LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                    .mask(Image(nsImage: mark).resizable())
                    .frame(width: 76, height: 76)
                    .accessibilityHidden(true)
            }
            Text("potato")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .tracking(-0.7)
                .padding(.top, 8)
            Text(version.map { "Version \($0)  ·  Made by kriz" } ?? "Made by kriz")
                .foregroundStyle(.secondary)
                .padding(.top, 5)
            VStack(spacing: 0) {
                ContactLink("kriz@superset.ee", icon: "envelope", scheme: "mailto:")
                Divider().padding(.horizontal, 14)
                ContactLink("github.com/Krizz", icon: "chevron.left.forwardslash.chevron.right", scheme: "https://")
            }
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
            .padding(.top, 26)
        }
        .padding(24)
        .frame(width: 344)
        .background {
            RadialGradient(colors: [Color.cyan.opacity(0.13), .clear], center: .top, startRadius: 0, endRadius: 194)
                .background(Color(white: 0.07))
        }
    }
}

private struct ContactLink: View {
    let address: String
    let icon: String
    let url: URL
    @State private var hovering = false

    init(_ address: String, icon: String, scheme: String) {
        self.address = address
        self.icon = icon
        url = URL(string: scheme + address)!
    }

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(.cyan).frame(width: 20)
                Text(verbatim: address).fontWeight(.medium)
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .contentShape(Rectangle())
            .background(.white.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.scheme == "mailto" ? address : url.absoluteString, forType: .string)
            }
        }
    }
}
