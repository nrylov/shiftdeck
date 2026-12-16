import ShiftCore
import SwiftUI

struct HostWorkspace: View {
    @ObservedObject var local: Dashboard
    @State private var selected: SSHHost?
    @State private var hosts: [SSHHost: Dashboard] = [:]
    @State private var choosing = false

    var body: some View {
        let model = selected.flatMap { hosts[$0] } ?? local
        DashboardView(model: model) { choosing = true }
            .id(selected)
            .focusedSceneValue(\.activeDashboard, model)
            .sheet(isPresented: $choosing) {
                HostChooser(connected: selected, useLocal: {
                    selected = nil
                    choosing = false
                }) { remote, snapshot in
                    if let known = hosts[remote] {
                        known.deck = snapshot.deck
                        known.connectionIssue = nil
                    }
                    else { hosts[remote] = Dashboard(host: HostAccess(remote: remote), snapshot: snapshot) }
                    selected = remote
                    choosing = false
                }
            }
    }
}

private struct HostChooser: View {
    let connected: SSHHost?
    let useLocal: () -> Void
    let open: (SSHHost, HostSnapshot) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lastSSHHost") private var lastHost = ""
    @AppStorage("lastTurnspanPath") private var lastPath = ""
    @State private var destination = ""
    @State private var executable = ""
    @State private var connecting = false
    @State private var problem: String?

    var body: some View {
        SheetFrame(title: "Choose Mac", subtitle: "Run Turnspan on this Mac or connect to another Mac over SSH.") {
            Button("Use This Mac", action: useLocal).disabled(connected == nil || connecting)
            Divider()
            TextField("SSH host or alias", text: $destination, prompt: Text("user@macstudio.local"))
                .textFieldStyle(.roundedBorder).disabled(connecting)
            DisclosureGroup("Advanced") {
                TextField("Path to turnspan on the remote Mac", text: $executable,
                          prompt: Text("/path/to/turnspan")).textFieldStyle(.roundedBorder)
                Text("Leave blank to use Turnspan in Applications or the CLI in ~/.local/bin. Paths here are on the host.")
                    .foregroundStyle(muted).font(.caption)
            }.disabled(connecting)
            Text("Use a host that already accepts SSH key sign-in from this Mac and has the same Turnspan build installed.")
                .foregroundStyle(muted).font(.caption)
            if let problem {
                Text(problem).foregroundStyle(.orange).font(.caption).textSelection(.enabled)
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.disabled(connecting)
                Spacer()
                Button(connecting ? "Connecting…" : "Connect") { connect() }
                    .buttonStyle(DeckPrimaryButton()).disabled(connecting || destination.isEmpty)
            }
        }.onAppear {
            destination = connected?.destination ?? lastHost
            executable = connected?.executable ?? lastPath
        }
    }

    private func connect() {
        connecting = true
        problem = nil
        Task {
            defer { connecting = false }
            do {
                let host = try SSHHost(destination: destination, executable: executable)
                let snapshot: HostSnapshot = try await HostAccess(remote: host).call(.snapshot)
                lastHost = host.destination
                lastPath = host.executable
                open(host, snapshot)
            } catch { problem = error.localizedDescription }
        }
    }
}
