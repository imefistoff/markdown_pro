import SwiftUI
import MarkdownProCore

struct AppSettingsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var pet = PetController.shared
    @State private var owner = ""
    @State private var repo = "markdownpro-sync"
    @State private var token = ""
    @State private var status: String?
    @State private var skillState: SkillInstall.State = .notInstalled
    @State private var installError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sync").font(.title2.bold())
            if AppFlavor.current == .dev {
                Text("Sync runs only in the release app.").foregroundStyle(.secondary)
            } else if let target = store.syncTargetLabel {
                HStack {
                    Text("Connected — \(target)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Disconnect") { store.disconnectSync() }
                }
            } else {
                TextField("owner", text: $owner)
                TextField("repo", text: $repo)
                SecureField("fine-grained token (Contents: read/write)", text: $token)
                HStack {
                    Button("Verify & Connect") { connect() }
                        .disabled(owner.isEmpty || repo.isEmpty || token.isEmpty)
                    if let status { Text(status).font(.caption).foregroundStyle(.red) }
                }
                Text("Create an empty private repo on GitHub first, then a fine-grained token scoped to just that repo (Contents: read/write).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text("Available to adopt").font(.headline)
            if store.adoptable.isEmpty {
                Text(store.syncTargetLabel == nil ? "Connect a GitHub repo first." : "No unadopted projects found.")
                    .foregroundStyle(.secondary)
            } else {
                List(store.adoptable) { project in
                    HStack { Text(project.name); Spacer(); Button("Adopt") { store.adopt(project) } }
                }
            }
            Divider()
            Text("Skills").font(.headline)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(SkillInstaller.skillName)
                    Text(SkillInstaller.destinationPath)
                        .font(.caption2).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                switch skillState {
                case .installed:
                    Text("Installed").font(.caption).foregroundStyle(.secondary)
                case .notInstalled, .updateAvailable:
                    Button(skillState == .notInstalled ? "Install" : "Update") {
                        do { try SkillInstaller.install(); skillState = SkillInstaller.state() }
                        catch { installError = error.localizedDescription }
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("installSkillButton")
                }
            }
            if let installError {
                Text(installError).font(.caption).foregroundStyle(.red)
            }
            Text("Makes the round-table skill available to Claude Code sessions.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Toggle("Show the sea monster in the notch", isOn: $pet.isOn)
                .accessibilityIdentifier("seaMonsterToggle")
            Text(pet.isOn ? pet.problem ?? "It shows what your Claude chats on this Mac are doing."
                          : "It shows what your Claude chats on this Mac are doing.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            LabeledContent("Version", value: BuildInfo.label)
                .accessibilityIdentifier("buildLabel")
            Spacer()
        }
        .padding(20).frame(width: 460, height: 640).textFieldStyle(.roundedBorder)
        .onAppear {
            store.refreshAdoptable()
            skillState = SkillInstaller.state()
        }
    }

    private func connect() {
        status = store.connectGitHub(owner: owner.trimmingCharacters(in: .whitespaces),
                                     repo: repo.trimmingCharacters(in: .whitespaces),
                                     token: token.trimmingCharacters(in: .whitespaces))
        if status == nil { token = "" }
    }
}
