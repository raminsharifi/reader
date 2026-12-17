import AVFoundation
import Darwin
import ReaderCore
import SwiftUI

struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case appearance = "Appearance", voice = "Voice", server = "Homelab"
        var id: Self { self }
    }

    let model: ReaderModel
    @State var pane: Pane
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var tunnel = false
    @State private var serverURL = ""
    @State private var modelID = ""
    @State private var voice = "alba"
    @State private var profile = VoiceProfile.caramel
    @State private var caramelVoice = "caramel-2-female"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            Form {
                Picker("Settings page", selection: $pane) {
                    ForEach(Pane.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                switch pane {
                case .appearance: appearance
                case .voice: voices
                case .server: server
                }
            }
            .scrollContentBackground(.hidden)
            .listRowSeparatorTint(palette.muted.opacity(0.2))
            .background(palette.background)
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onChange(of: phase, initial: true) { _, state in
            if state == .active { tunnel = Self.hasTunnel() }
        }
        .onAppear {
            serverURL = model.preferences.serverURL
            modelID = model.preferences.serverModel?.id ?? ""
            profile = model.preferences.profile.downloadable ? model.preferences.profile : .caramel
            caramelVoice = model.preferences.caramelVoice ?? "caramel-2-female"
            voice = model.preferences.studioVoice
        }
    }

    @ViewBuilder private var appearance: some View {
        Section("Theme") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 10)], spacing: 10) {
                ForEach(Theme.allCases) { theme in
                    themeSwatch(theme)
                }
            }
            .padding(.vertical, 6)
        }
        Section("Reading") {
            LabeledContent("Text size", value: model.preferences.fontSize.formatted() + " pt")
            Slider(value: preference(\.fontSize), in: 14...42, step: 1) { Text("Text size") }
            LabeledContent("Line spacing", value: model.preferences.lineHeight.formatted(.number.precision(.fractionLength(2))))
            Slider(value: preference(\.lineHeight), in: 1.15...2.1, step: 0.05) { Text("Line spacing") }
            Toggle("Serif font", isOn: preference(\.serif))
            Toggle("Keep display awake while reading", isOn: preference(\.keepAwake))
            Toggle("Compact playback controls", isOn: preference(\.compactPlayer))
            Picker("PDF and EPUB view", selection: preference(\.layout)) {
                ForEach(ReaderLayout.allCases) { Text($0.rawValue).tag($0) }
            }
        }
    }

    private func themeSwatch(_ theme: Theme) -> some View {
        let colors = Palette(theme)
        return Button {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
                model.updatePreference(\.theme, theme)
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7).fill(colors.accent.gradient)
                        Image(systemName: "book.pages").foregroundStyle(colors.actionInk)
                    }
                    .frame(width: 32, height: 36)
                    .rotation3DEffect(.degrees(reduceMotion || model.preferences.theme == theme ? 0 : 25),
                                      axis: (x: 0, y: 1, z: 0))
                    .shadow(color: colors.accent.opacity(0.3), radius: 3, x: 2, y: 2)
                    .accessibilityHidden(true)
                    Circle().fill(colors.highlight).frame(width: 13, height: 13)
                    Spacer()
                    if model.preferences.theme == theme { Image(systemName: "checkmark.circle.fill") }
                }
                Text(theme.rawValue).font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(colors.ink)
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 65, alignment: .leading)
            .background(colors.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(colors.accent.opacity(0.4)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.preferences.theme == theme ? .isSelected : [])
    }

    @ViewBuilder private var voices: some View {
        Section("Narration") {
            LabeledContent("In use", value: model.preferences.profile.rawValue)
            Stepper(value: Binding(
                get: { Int((model.preferences.speed * 20).rounded()) },
                set: { model.updatePreference(\.speed, Double($0) / 20) }
            ), in: 10...40) {
                LabeledContent("Playback speed", value: model.preferences.speed.formatted() + "×")
            }
        }
        Section {
            Picker("Profile", selection: Binding(
                get: { profile.caramelBits == nil ? profile : .caramel },
                set: { profile = $0 }
            )) {
                Text("Caramel-2").tag(VoiceProfile.caramel)
                Text("Studio · PocketTTS").tag(VoiceProfile.studio)
                Text("Battery Saver · Gradium").tag(VoiceProfile.battery)
            }.disabled(model.downloadProgress != nil)
            if profile.caramelBits != nil {
                Group {
                    Picker("Quality", selection: Binding(
                        get: { profile },
                        set: { choice in
                            profile = choice
                            if model.preferences.profile.caramelBits != nil,
                               model.voices.installed(choice, voice: caramelVoice) {
                                model.useLocalVoice(choice, voice: caramelVoice)
                            }
                        }
                    )) {
                        Text("Original").tag(VoiceProfile.caramel)
                        Text("8-bit").tag(VoiceProfile.caramel8)
                        Text("4-bit").tag(VoiceProfile.caramel4)
                    }.pickerStyle(.segmented).accessibilityIdentifier("settings.caramelQuality")
                    Picker("Caramel-2 voice", selection: $caramelVoice) {
                        Text("Female").tag("caramel-2-female")
                        Text("Male").tag("caramel-2-male")
                    }
                }.disabled(model.downloadProgress != nil)
                if !VoiceAssets.supportsCaramel {
                    Text("Caramel-2 requires a physical iPad with an A14 or newer GPU.")
                }
            }
            if profile == .studio {
                Picker("Studio voice", selection: $voice) {
                    Text("Alba").tag("alba")
                    Text("Anna").tag("anna")
                }.disabled(model.downloadProgress != nil)
            }
            let selected = profile.caramelBits != nil ? caramelVoice : (profile == .studio ? voice : "default")
            let installed = model.voices.installed(profile, voice: selected)
            if let progress = model.downloadProgress {
                ProgressView("Downloading voice", value: progress).tint(palette.highlight)
                Button("Cancel Download") { model.cancelDownload() }
            } else if installed && profile == model.preferences.profile && selected == model.preferences.localVoice {
                Label("In use", systemImage: "checkmark.circle.fill").foregroundStyle(palette.accent)
            } else {
                Button(installed ? "Use \(profile.rawValue)" : "Download & Use") {
                    if installed {
                        model.useLocalVoice(profile, voice: selected)
                    } else {
                        model.downloadVoice(profile, voice: selected)
                    }
                }
                .disabled(profile.caramelBits != nil && !VoiceAssets.supportsCaramel)
                .accessibilityIdentifier("settings.useLocalVoice")
                .id(model.installedVersion)
            }
        } header: {
            Text("Local neural voices")
        } footer: {
            if profile.caramelBits != nil {
                Text("English · 48 kHz · One 2.39 GB download for both voices and all quality levels. Original uses 16-bit weights. Choose 8-bit to save memory or 4-bit for the smallest footprint with some loss of quality. Keep Phonon open for Caramel-2 playback and export.")
            } else {
                Text(profile == .studio ? "PocketTTS, English. About 134–136 MB." : "Gradium Phonon, English. About 85 MB.")
            }
        }
        Section("Apple Voice") {
            Picker("System voice", selection: preference(\.appleVoice)) {
                Text("System default").tag("")
                ForEach(AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
                    .sorted { ($0.name, $0.identifier) < ($1.name, $1.identifier) }, id: \.identifier) { voice in
                    Text("\(voice.name) (\(voice.language))").tag(voice.identifier)
                }
            }
            Button("Use Apple Voice") { model.updatePreference(\.profile, .system) }
        }
        Section("Homelab") {
            Button("Configure Server") { pane = .server }
            if model.preferences.serverModel != nil {
                Button("Use Homelab Server") { model.updatePreference(\.profile, .server) }
            }
        }
    }

    @ViewBuilder private var server: some View {
        Section("Address") {
            DisclosureGroup("Connect over Tailscale") {
                Text("Connect this iPad and the speech server to the same tailnet. Enter the server’s private HTTPS address, list its models, then select a voice and choose Use Homelab Server.")
                Text("Only use a server you trust. Homelab narration and export send the selected text to that server.")
                Text("A tunnel indicator alone cannot confirm the route to your server. Use Connect and List Models to check reachability.")
                    .font(.footnote)
            }
            Button { tunnel = Self.hasTunnel() } label: {
                Label(tunnel ? "VPN interface detected" : "No VPN interface detected",
                      systemImage: tunnel ? "network.badge.shield.half.filled" : "network")
            }
            .accessibilityHint("Refresh the tunnel check")
            TextField("https://homelab.tailnet.ts.net", text: $serverURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("settings.serverURL")
            Button("Connect and List Models") { model.refreshServer(serverURL) }
                .disabled(model.serverProgress != nil)
            if let catalog = model.catalog, (try? SpeechClient.normalize(serverURL)) == model.preferences.serverURL {
                LabeledContent("Last connected backend", value: catalog.backend)
            }
            if let label = model.serverProgress {
                if let progress = model.serverFraction { ProgressView(label, value: progress) }
                else { ProgressView(label) }
                Button("Cancel") { model.cancelServer() }
            }
        }
        Section("Speech Model") {
            if let current = model.preferences.serverModel { LabeledContent("Configured", value: current.id) }
            TextField("Model ID (optional)", text: $modelID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Apply Model") { model.configureServer(serverURL, model: modelID.trimmingCharacters(in: .whitespacesAndNewlines)) }
                .disabled(model.serverProgress != nil)
            if let model = model.preferences.serverModel {
                Picker("Voice", selection: preference(\.serverVoice)) {
                    ForEach(model.voices, id: \.self) { Text($0).tag($0) }
                }
                Button("Use Homelab Server") { self.model.updatePreference(\.profile, .server) }
            }
        }
        if let catalog = model.catalog, (try? SpeechClient.normalize(serverURL)) == model.preferences.serverURL, !catalog.entries.isEmpty {
            Section("Available Models") {
                ForEach(catalog.entries) { entry in
                    Button {
                        modelID = entry.id
                        model.configureServer(serverURL, model: entry.id)
                    } label: {
                        ServerModelRow(entry: entry)
                    }
                    .disabled(model.serverProgress != nil)
                }
                Text("Fit estimates use the server backend, memory and model size. Missing memory uses a typical budget. Scores are out of 100. Approximate dates refer to model families.")
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
            }
        }
        Section {
            Toggle("Send text here if a local neural voice fails", isOn: Binding(
                get: { !model.preferences.serverURL.isEmpty && model.preferences.fallbackURL == model.preferences.serverURL },
                set: { model.updatePreference(\.fallbackURL, $0 ? model.preferences.serverURL : "") }
            ))
            .disabled(model.preferences.serverModel == nil || serverURL != model.preferences.serverURL)
        } header: {
            Text("Fallback")
        } footer: {
            if !model.preferences.serverURL.isEmpty { Text(model.preferences.serverURL) }
        }
    }

    // As on Android, this is an interface hint only. No packets or addresses
    // are collected, and an unrelated VPN may also provide this interface.
    private static func hasTunnel() -> Bool {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return false }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            guard entry.ifa_flags & UInt32(IFF_UP) != 0,
                  let family = entry.ifa_addr?.pointee.sa_family, Int32(family) == AF_INET || Int32(family) == AF_INET6,
                  let name = entry.ifa_name else { continue }
            if String(cString: name).hasPrefix("utun") { return true }
        }
        return false
    }

    private func preference<T>(_ key: WritableKeyPath<Preferences, T>) -> Binding<T> {
        Binding(get: { model.preferences[keyPath: key] }, set: { model.updatePreference(key, $0) })
    }
}


private struct ServerModelRow: View {
    let entry: ServerCatalog.Entry
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let fit = entry.fit
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            Text(fit.score.formatted())
                .font(.headline.monospacedDigit())
                .foregroundStyle(palette.ink)
                .frame(minWidth: 44, minHeight: 44)
                .background(palette.highlight.opacity(0.2), in: Circle())
                .accessibilityLabel("Estimated server fit \(fit.score) out of 100")
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).font(.headline).foregroundStyle(palette.ink)
                let size = (fit.estimatedSize ? "≈" : "") + fit.sizeMB.formatted() + " MiB"
                let date = fit.release.map { (fit.estimatedRelease ? "≈" : "") + $0 }
                Text([fit.label, size, date].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(palette.muted)
                Label(entry.loaded ? "Available" : "Install on server", systemImage: entry.loaded ? "checkmark.circle" : "arrow.down.circle")
                    .font(.footnote.weight(.semibold))
            }
        }
        .multilineTextAlignment(.leading)
        .accessibilityElement(children: .combine)
    }
}
