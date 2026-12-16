import ShiftCore
import SwiftUI

struct AgentModelPicker: View {
    private enum ModelSelection: Hashable {
        case providerDefault
        case model(String)
        case custom
    }

    let account: Account
    let demo: Bool
    let host: HostAccess
    @Binding var modelID: String
    @Binding var effort: Effort?
    @State private var catalog: [AgentModel]?
    @State private var custom = false
    @State private var customID = ""

    private var models: [AgentModel] { catalog ?? AgentModel.presets(for: account.provider) }

    private var selection: ModelSelection {
        if custom { return .custom }
        if modelID.isEmpty { return .providerDefault }
        return models.contains { $0.id == modelID } ? .model(modelID) : .custom
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Picker("Model", selection: Binding(get: { selection }, set: choose)) {
                    Text("Provider default").tag(ModelSelection.providerDefault)
                    ForEach(models) { entry in
                        Text(entry.name).tag(ModelSelection.model(entry.id))
                    }
                    Divider()
                    Text("Custom model…").tag(ModelSelection.custom)
                }
                Picker("Effort", selection: $effort) {
                    Text("Provider default").tag(nil as Effort?)
                    ForEach(Effort.supported(by: account.provider), id: \.self) { value in
                        Text(value.label).tag(Optional(value))
                    }
                }.fixedSize()
            }
            if selection == .custom {
                TextField("Model ID or alias", text: $modelID).textFieldStyle(.roundedBorder)
            }
        }.task(id: account.id) {
            guard !demo && account.provider != .claude else { return }
            do {
                let models = try await host.call(.models(account), as: [AgentModel].self)
                if !Task.isCancelled && !models.isEmpty { catalog = models }
            } catch {
                // The built-in choices remain available when the client cannot list its models.
            }
        }
    }

    private func choose(_ value: ModelSelection) {
        if selection == .custom { customID = modelID }
        custom = value == .custom
        switch value {
        case .providerDefault: modelID = ""
        case .model(let id): modelID = id
        case .custom: modelID = customID
        }
    }
}
