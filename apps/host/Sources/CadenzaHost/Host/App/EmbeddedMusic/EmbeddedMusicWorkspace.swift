import AppKit
import SwiftUI
import WebKit

struct EmbeddedMusicWorkspace: View {
    @Bindable var model: HostModel
    var controller: EmbeddedMusicWorkspaceController
    let isSelected: Bool

    var body: some View {
        ZStack {
            if let webView = controller.webView {
                EmbeddedMusicWebView(webView: webView)
                    .accessibilityLabel("Cadenza Host Music workspace")
            } else {
                unavailable
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .opacity(isSelected ? 1 : 0)
        .allowsHitTesting(isSelected)
        .accessibilityHidden(!isSelected)
        .background(EmbeddedMusicLifecycleObserver(controller: controller).frame(width: 0, height: 0))
        .onAppear { controller.update(model: model, isSelected: isSelected) }
        .onChange(of: model.selectedSection) { _, _ in
            controller.update(model: model, isSelected: model.selectedSection == .musicWorkspace)
        }
        .onChange(of: model.running) { _, _ in
            controller.update(model: model, isSelected: model.selectedSection == .musicWorkspace)
        }
        .onChange(of: model.service.map(ObjectIdentifier.init)) { _, _ in
            controller.update(model: model, isSelected: model.selectedSection == .musicWorkspace)
        }
        .onChange(of: isSelected) { _, selected in controller.update(model: model, isSelected: selected) }
        .onDisappear { controller.viewDisappeared() }
    }

    @ViewBuilder private var unavailable: some View {
        VStack(spacing: 12) {
            if controller.isLoading {
                ProgressView()
                    .controlSize(.regular)
            } else {
                Image(systemName: "music.note.list")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(controller.statusTitle)
                .font(.title3.weight(.semibold))
            Text(controller.statusMessage)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)
            if controller.statusTitle != "Cadenza Host is stopped" && !model.configuration.webEnabled {
                Button("Open Network Settings") { model.selectedSection = .network }
                    .buttonStyle(.borderedProminent)
            } else if !model.running && !model.starting {
                Button("Start Cadenza Host") { Task { await model.start() } }
                    .buttonStyle(.borderedProminent)
            } else if model.running && model.configuration.webEnabled {
                Button("Retry") { controller.retry() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
