import SwiftUI

enum Credits {
    static let company = "NOVARTSOFT SRL"
    static let site = "novartsoft.com"
    static let url = URL(string: "https://novartsoft.com")!
}

/// Brand image from Resources, with a dark mode variant.
struct BrandImage: View {
    let name: String
    let type: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let url = Bundle.main.url(forResource: "\(name)-\(scheme == .dark ? "dark" : "light")", withExtension: type),
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
        }
    }
}

/// The quiet signature at the bottom of the sidebar.
struct CreditFooter: View {
    var body: some View {
        Link(destination: Credits.url) {
            HStack(spacing: 8) {
                BrandImage(name: "novartsoft-mark", type: "svg").frame(width: 20, height: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Created by").foregroundStyle(.secondary)
                    Text(Credits.company).fontWeight(.medium)
                }
                .font(.caption)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(Credits.site)")
    }
}

struct AboutPane: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
                    Text("NovartMac").font(.title.weight(.semibold))
                    Text("Version \(version)").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            Section("Created By") {
                VStack(spacing: 12) {
                    BrandImage(name: "novartsoft-logo", type: "png").frame(width: 230).accessibilityLabel("NOVARTSOFT")
                }
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                LabeledContent("Company", value: Credits.company)
                LabeledContent("Website") { Link(Credits.site, destination: Credits.url) }
            }
        }
        .formStyle(.grouped)
    }
}
