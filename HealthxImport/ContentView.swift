import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {

    @StateObject private var state = ImportState()
    @State private var showingPicker   = false
    @State private var showingSettings = false
    @State private var timezoneID      = TimeZone.current.identifier

    private let healthKit = HealthKitService()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Spacer()
                heroSection
                Spacer()
                actionSection
                    .padding(.horizontal, 24)
                Spacer()
                Spacer()
            }
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingSettings = true } label: {
                        Image(systemName: "gear")
                    }
                    .disabled(state.phase.isActive)
                }
            }
            .sheet(isPresented: $showingSettings) { settingsSheet }
            .fileImporter(
                isPresented: $showingPicker,
                allowedContentTypes: [.zip],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    startImport(from: url)
                }
            }
        }
    }

    // MARK: – Hero

    private var heroSection: some View {
        VStack(spacing: 14) {
            Image(systemName: "heart.text.clipboard.fill")
                .font(.system(size: 76))
                .foregroundStyle(.red.gradient)
            Text("HealthxImport")
                .font(.largeTitle.bold())
            Text("Import your full Fitbit history into Apple Health.\nFree. Private. No limits.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
    }

    // MARK: – Action area (switches on phase)

    @ViewBuilder
    private var actionSection: some View {
        switch state.phase {
        case .idle:
            idleCard
        case .working(let label, let progress):
            workingCard(label: label, progress: progress)
        case .done(let summary):
            doneCard(summary)
        case .failed(let msg):
            failedCard(msg)
        }
    }

    // MARK: – Cards

    private var idleCard: some View {
        VStack(spacing: 14) {
            Button {
                showingPicker = true
            } label: {
                Label("Select Fitbit Export ZIP", systemImage: "folder.badge.plus")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(.red.gradient)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            Text("Export from Fitbit via Google Takeout, then\nselect the downloaded ZIP here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func workingCard(label: String, progress: Double) -> some View {
        VStack(spacing: 18) {
            ProgressView(value: progress)
                .tint(.red)
                .scaleEffect(y: 2)
                .padding(.horizontal)
            Text(label)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("\(Int(progress * 100))% complete")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
    }

    private func doneCard(_ summary: ImportSummary) -> some View {
        VStack(spacing: 16) {
            Label("Import Complete", systemImage: "checkmark.circle.fill")
                .font(.title2.bold())
                .foregroundStyle(.green)

            Text("\(summary.total.formatted()) records added to Apple Health")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(summary.results) { r in
                    HStack(spacing: 8) {
                        Image(systemName: r.symbol)
                            .foregroundStyle(.red)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.name).font(.caption.bold())
                            Text(r.count.formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
            }

            Button { state.reset() } label: {
                Label("Import Another File", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private func failedCard(_ message: String) -> some View {
        VStack(spacing: 16) {
            Label("Import Failed", systemImage: "xmark.circle.fill")
                .font(.title2.bold())
                .foregroundStyle(.red)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button { state.reset() } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    // MARK: – Settings sheet

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section("Timezone") {
                    Picker("Your timezone", selection: $timezoneID) {
                        ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { id in
                            Text(id).tag(id)
                        }
                    }
                    Text("Should match the timezone you were in when wearing your Fitbit.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("About") {
                    LabeledContent("Version", value: "1.0")
                    Link("Source on GitHub",
                         destination: URL(string: "https://github.com/saulmc/HealthxImport")!)
                    Link("Report an Issue",
                         destination: URL(string: "https://github.com/saulmc/HealthxImport/issues")!)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingSettings = false }
                }
            }
        }
    }

    // MARK: – Import

    private func startImport(from url: URL) {
        let tz     = TimeZone(identifier: timezoneID) ?? .current
        let parser = FitbitParser(timezone: tz, healthKit: healthKit)

        Task {
            do {
                let summary = try await parser.importFromZip(at: url) { label, progress in
                    state.update(label: label, progress: progress)
                }
                state.finish(summary: summary)
            } catch {
                state.fail(message: error.localizedDescription)
            }
        }
    }
}

#Preview {
    ContentView()
}
