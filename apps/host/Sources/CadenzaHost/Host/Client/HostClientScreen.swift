import SwiftUI

struct HostClientScreen: View {
    @Bindable var model: HostModel

    var body: some View {
        HSplitView {
            HostClientSearchPane(model: model)
                .frame(minWidth: 360, idealWidth: 490)
            HostClientPlaybackPane(model: model)
                .frame(minWidth: 370, idealWidth: 470)
        }
        .padding(18)
        .frame(minWidth: 780, minHeight: 520)
        .onChange(of: model.clientScope) { _, _ in
            if !model.clientQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.searchClient()
            }
        }
    }
}
