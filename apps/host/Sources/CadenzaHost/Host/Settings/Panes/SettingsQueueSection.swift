import SwiftUI

struct SettingsQueueSection: View {
    let model: HostModel
    @State private var removal: UnmatchedRequest?

    var body: some View {
        let requests = unmatchedRequests()
        if !requests.isEmpty {
            Section {
                ForEach(requests) { request in
                    requestRow(request)
                }
            } header: {
                Text("Queue")
            } footer: {
                Text(
                    "Cadenza Host matches saved requests to Music on its own. Only requests it cannot match safely appear here."
                )
            }
            .confirmationDialog(
                "Remove this saved request?", isPresented: isConfirmingRemoval, titleVisibility: .visible,
                presenting: removal
            ) { request in
                Button("Remove Request", role: .destructive) { remove(request) }
                Button("Cancel", role: .cancel) {}
            } message: { request in
                Text("\(request.title) by \(request.artist) leaves Cadenza Host's queue. Music's queue is not changed.")
            }
        }
    }

    private func requestRow(_ request: UnmatchedRequest) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(request.title)
                Text(detail(for: request))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !request.candidates.isEmpty {
                Menu("Match to Row") {
                    ForEach(request.candidates) { candidate in
                        Button("Row \(candidate.position)") { choose(candidate.token, for: request) }
                    }
                }
                .fixedSize()
            }
            Button("Remove", role: .destructive) { removal = request }
        }
    }

    private func detail(for request: UnmatchedRequest) -> String {
        let place = request.candidates.isEmpty ? "Not in Music's queue" : "Choose the matching Music row"
        return "\(request.artist) · \(request.requesterName) · \(place)"
    }

    private var isConfirmingRemoval: Binding<Bool> {
        Binding(
            get: { removal != nil },
            set: { if !$0 { removal = nil } })
    }

    private func unmatchedRequests() -> [UnmatchedRequest] {
        (try? model.service?.queue.unmatchedRequests()) ?? []
    }

    private func choose(_ token: String, for request: UnmatchedRequest) {
        do {
            try model.service?.queue.bindRow(token, toRequest: request.id)
        } catch {
            model.showError("Could not match this request", error.localizedDescription)
        }
    }

    private func remove(_ request: UnmatchedRequest) {
        do {
            try model.service?.queue.removeUnmatchedRequest(request.id)
            model.notify("Removed \(request.title) from the queue.")
        } catch {
            model.showError("Could not remove this request", error.localizedDescription)
        }
    }
}
