import SwiftUI

struct ProcessManagerView: View {
  @EnvironmentObject var client: MacClient
  @Environment(\.dismiss) private var dismiss
  @State private var items: [ProcessItem] = []
  @State private var search = ""
  @State private var sort = "cpu"
  @State private var selected: ProcessItem?
  @State private var error = ""
  var body: some View {
    NavigationStack {
      VStack {
        Picker("Sort", selection: $sort) {
          Text("CPU").tag("cpu")
          Text("Memory").tag("memory")
        }.pickerStyle(.segmented).padding(.horizontal)
        if !error.isEmpty { Text(error).foregroundStyle(.orange).font(.caption) }
        List(filtered) { p in
          HStack {
            VStack(alignment: .leading) {
              Text(p.name.components(separatedBy: "/").last ?? p.name).font(.headline)
              Text("PID \(p.pid) · \(p.user)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing) {
              Text(String(format: "%.1f%%", p.cpu_percent))
              Text(String(format: "%.1f MB", p.memory_mb)).font(.caption).foregroundStyle(
                .secondary)
            }
          }.swipeActions { Button("Terminate", role: .destructive) { selected = p } }.contextMenu {
            Button("Terminate…", role: .destructive) { selected = p }
          }
        }
      }.searchable(text: $search).navigationTitle("Processes").toolbar {
        Button("Done") { dismiss() }
      }.confirmationDialog(
        "Terminate \(selected?.name ?? "process")?",
        isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })
      ) {
        if let p = selected {
          Button("Kill (SIGTERM)", role: .destructive) { kill(p, false) }
          Button("Force Kill (SIGKILL)", role: .destructive) { kill(p, true) }
        }
      }.task {
        while !Task.isCancelled {
          await refresh()
          try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
      }
    }
  }
  private var filtered: [ProcessItem] {
    items.filter {
      search.isEmpty || "\($0.name) \($0.user) \($0.pid)".localizedCaseInsensitiveContains(search)
    }.sorted { sort == "memory" ? $0.memory_mb > $1.memory_mb : $0.cpu_percent > $1.cpu_percent }
  }
  private func refresh() async {
    do {
      let (b, _) = try await client.request("processes")
      items = try JSONDecoder().decode([ProcessItem].self, from: b)
      error = ""
    } catch { self.error = error.localizedDescription }
  }
  private func kill(_ p: ProcessItem, _ force: Bool) {
    selected = nil
    Task {
      await client.action("processes/\(p.pid)/kill", body: ["force": force])
      await refresh()
    }
  }
}
