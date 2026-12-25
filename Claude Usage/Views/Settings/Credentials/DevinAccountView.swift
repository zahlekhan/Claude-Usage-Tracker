import SwiftUI

struct DevinAccountView: View {
    var onDone: (() -> Void)?
    var onBack: (() -> Void)?
    @State private var usage: ClaudeUsage?
    @State private var errorMessage: String?
    @State private var loading = false

    var body: some View {
        VStack(spacing: 18) {
            ProviderLogoView(provider: .devin, size: 36)
            Text("Devin Desktop").font(.title2.bold())
            Text("devin.source".localized)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if loading {
                ProgressView().controlSize(.small)
            } else if let usage {
                if let plan = usage.planType { Text(plan).font(.headline) }
                ForEach(usage.quotas) { quota in
                    HStack {
                        Text((quota.window == .daily ? "usage.window.daily" : "usage.window.weekly").localized)
                        ProgressView(value: quota.usedPercentage, total: 100)
                        Text((quota.usedPercentage / 100).formatted(.percent.precision(.fractionLength(0...1))))
                            .monospacedDigit()
                    }
                }
            } else if let errorMessage {
                Text(errorMessage).foregroundStyle(.orange).multilineTextAlignment(.center)
            }
            HStack {
                if let onBack { Button("common.back".localized, action: onBack) }
                Button("common.refresh".localized) { Task { await refresh() } }.disabled(loading)
                if let onDone {
                    Button("common.done".localized, action: onDone)
                        .buttonStyle(.borderedProminent)
                        .disabled(loading || usage == nil)
                }
            }
        }
        .frame(maxWidth: 410)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await refresh() }
    }

    @MainActor private func refresh() async {
        loading = true
        defer { loading = false }
        do {
            usage = try await DevinUsageProvider.shared.read()
            errorMessage = nil
        } catch {
            usage = nil
            errorMessage = (error as? AppError)?.message ?? error.localizedDescription
        }
    }
}
