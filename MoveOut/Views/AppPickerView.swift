import AppKit
import SwiftUI

/// First screen: every app that can be removed, ready to click. Dropping an app anywhere works too.
struct AppPickerView: View {
    let isTargeted: Bool
    let errorMessage: String?
    let onPick: (URL) -> Void
    let onBrowse: () -> Void

    @State private var apps: [InstalledApp]?
    @State private var search = ""

    private var matches: [InstalledApp] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return (apps ?? []).filter { query.isEmpty || $0.name.localizedStandardContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Which app do you want to remove?")
                            .font(.title2.weight(.semibold))
                        Text("Pick one, or drop it here. You'll see its files before anything is removed.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Browse...", action: onBrowse)
                        .help("Choose an app stored somewhere else")
                }

                TextField("Search apps", text: $search, prompt: Text("Search apps"))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .onSubmit {
                        if matches.count == 1 { onPick(matches[0].url) }
                    }

                if let errorMessage {
                    Label {
                        Text(errorMessage)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            ScrollView {
                if apps == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                } else if matches.isEmpty {
                    VStack(spacing: 6) {
                        Text(search.isEmpty ? "No removable apps found" : "No app called \u{201C}\(search)\u{201D}")
                            .font(.headline)
                        Text("If it is stored somewhere else, use Browse or drop it here.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8, alignment: .top)], spacing: 8) {
                        ForEach(matches) { app in
                            AppTile(app: app) { onPick(app.url) }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }

            Divider()

            Text("Works offline · Never asks for your password · Moves to Trash by default")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.vertical, 10)
        }
        .overlay {
            if isTargeted {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.app.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(Color.accentColor)
                    Text("Drop to see its files")
                        .font(.title2.weight(.semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.94))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                        .padding(10)
                }
            }
        }
        .task {
            apps = await AppInspector.installedApps()
        }
    }
}

private struct AppTile: View {
    let app: InstalledApp
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                Text(app.name)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .background(isHovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(app.url.path)
    }
}
