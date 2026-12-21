import SwiftUI
import AppKit

struct SavedProject: Codable, Identifiable, Equatable {
    let path: String
    var name: String
    var engine: String
    var remote: Bool
    var lastOpened: Double
    var id: String { (remote ? "r:" : "l:") + path }
    var displayPath: String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
    var shellCommand: String {
        let escaped = path.replacingOccurrences(of: "\"", with: "\\\"")
        return "cd \"\(escaped)\""
    }
    var icon: String {
        switch engine {
        case "Unreal": return "cube.transparent"
        case "Godot": return "gamecontroller"
        case "Web": return "globe"
        case "Xcode": return "hammer"
        default: return "folder.fill"
        }
    }
}

enum ProjectStore {
    static let url = ObserverFiles.dir.appendingPathComponent("projects.json")
    static func load() -> [SavedProject] {
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([SavedProject].self, from: data) else { return [] }
        return items.sorted { $0.lastOpened > $1.lastOpened }
    }
    static func save(_ items: [SavedProject]) {
        try? FileManager.default.createDirectory(at: ObserverFiles.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(Array(items.prefix(40))) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

@MainActor extension Studio {
    func rememberProject(path: String, name: String, engine: String, remote: Bool) {
        let clean = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != NSHomeDirectory(), clean != "/" else { return }
        var list = savedProjects
        let label = name.isEmpty ? (clean as NSString).lastPathComponent : name
        let now = Date().timeIntervalSince1970
        if let idx = list.firstIndex(where: { $0.path == clean && $0.remote == remote }) {
            list[idx].name = label
            if !engine.isEmpty { list[idx].engine = engine }
            list[idx].lastOpened = now
        } else {
            list.insert(SavedProject(path: clean, name: label, engine: engine, remote: remote, lastOpened: now), at: 0)
        }
        list.sort { $0.lastOpened > $1.lastOpened }
        if list != savedProjects {
            savedProjects = list
            ProjectStore.save(list)
        }
    }

    func removeProject(_ p: SavedProject) {
        savedProjects.removeAll { $0.id == p.id }
        ProjectStore.save(savedProjects)
    }

    func copyProjectForTerminal(_ p: SavedProject) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(p.shellCommand, forType: .string)
        copiedProjectID = p.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            if self?.copiedProjectID == p.id { self?.copiedProjectID = "" }
        }
    }

    func syncProject(_ p: SavedProject) {
        copyProjectForTerminal(p)
        showProjects = false
        mini = p.remote
        attach(path: p.path)
    }
}

struct ProjectsView: View {
    @EnvironmentObject var m: Studio
    @State private var hoveredID = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("PROJECTS").font(.mono(10, .semibold)).foregroundStyle(Color.sub)
                Spacer()
                Text("Click a project to copy cd command & sync").font(.system(size: 11)).foregroundStyle(Color.quiet)
                Button { m.folderPanel() } label: {
                    Label("Add", systemImage: "plus").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.label)
                        .padding(.horizontal, 8).frame(height: 22)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).help("Add a project folder")
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color(hex: 0x16191F))
            Rule()

            if m.savedProjects.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "folder.badge.plus").font(.system(size: 28)).foregroundStyle(Color.quiet)
                    Text("No projects yet").font(.system(size: 14, weight: .semibold))
                    Text("Open any Hermes terminal or click Add above.\nHermes View remembers every project automatically.")
                        .font(.system(size: 12)).foregroundStyle(Color.sub).multilineTextAlignment(.center)
                    Spacer()
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(m.savedProjects) { p in
                            let isActive = m.current?.root == p.path && m.mini == p.remote
                            let isCopied = m.copiedProjectID == p.id
                            HStack(spacing: 10) {
                                Image(systemName: p.icon)
                                    .font(.system(size: 15))
                                    .foregroundStyle(isActive ? Color.amber : Color.sub)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(p.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.label).lineLimit(1)
                                        if !p.engine.isEmpty {
                                            Text(p.engine.uppercased()).font(.mono(9, .semibold))
                                                .foregroundStyle(Color.amber)
                                                .padding(.horizontal, 5).padding(.vertical, 1)
                                                .background(Color.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                                        }
                                        if p.remote {
                                            Text(ObserverFiles.remoteHostLabel).font(.mono(9, .medium))
                                                .foregroundStyle(Color.quiet)
                                                .padding(.horizontal, 5).padding(.vertical, 1)
                                                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 3))
                                        }
                                    }
                                    Text(p.displayPath).font(.mono(10.5)).foregroundStyle(Color.quiet).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer(minLength: 8)
                                Button { m.copyProjectForTerminal(p) } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc").font(.system(size: 10))
                                        Text(isCopied ? "Copied" : "Copy").font(.system(size: 11, weight: .medium))
                                    }
                                    .foregroundStyle(isCopied ? Color.green : Color.label)
                                    .padding(.horizontal, 8).frame(height: 24)
                                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                                }.buttonStyle(.plain).help("Copy `cd \"\(p.path)\"` for your terminal")

                                Button { m.syncProject(p) } label: {
                                    Text(isActive ? "Active" : "Sync")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(isActive ? Color.green : Color.amber)
                                        .padding(.horizontal, 9).frame(height: 24)
                                        .background((isActive ? Color.green : Color.amber).opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                                }.buttonStyle(.plain).help("Copy path to clipboard and watch this project")

                                if hoveredID == p.id {
                                    Button { m.removeProject(p) } label: {
                                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.quiet)
                                            .frame(width: 20, height: 20)
                                    }.buttonStyle(.plain).help("Remove from list")
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(isActive ? Color.white.opacity(0.065) : (hoveredID == p.id ? Color.white.opacity(0.045) : Color(hex: 0x1A1D24)))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(isActive ? Color.amber.opacity(0.35) : Color.white.opacity(0.06), lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { m.syncProject(p) }
                            .onHover { hoveredID = $0 ? p.id : (hoveredID == p.id ? "" : hoveredID) }
                        }
                    }.padding(12)
                }
            }
        }.background(Color(hex: 0x111318))
    }
}
