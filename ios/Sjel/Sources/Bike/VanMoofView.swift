import SjelKit
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct VanMoofView: View {
    let bike: VanMoofBike
    let audioInUse: Bool

    @Environment(\.scenePhase) private var scenePhase
    @State private var audio = VanMoofBellAudio()
    @State private var hasKey = false
    @State private var hex = ""
    @State private var keyID = ""
    @State private var localError: String?
    @State private var choosingClip = false
    @State private var confirmingUpload = false
    @State private var confirmingProfile = false
    @State private var confirmingForgetKey = false
    @State private var pendingProfile: VanMoofAssistProfile?
    @State private var previousIdleTimer: Bool?

    var body: some View {
        SjelForm(hour: TodayClock.hour) {
            connection
            if bike.link.connected, let settings = bike.settings {
                shifting(settings)
                assist(settings)
                bell(settings)
            }
            if let status = localError ?? bike.message ?? bike.link.notice {
                Section { Text(status).font(.footnote) }
            }
        }
        .navigationTitle("VanMoof S3 / X3")
        // Leaving would stop the screen from staying on during the upload.
        .navigationBarBackButtonHidden(bike.progress != nil)
        .task {
            do { hasKey = try VanMoofKeychain.load() != nil }
            catch { localError = error.localizedDescription }
        }
        .fileImporter(isPresented: $choosingClip, allowedContentTypes: [.audio]) { result in
            do {
                localError = nil
                audio.choose(try result.get())
            } catch { localError = "Couldn't open the selected audio file." }
        }
        .confirmationDialog("Replace the Foghorn / Ping slot?", isPresented: $confirmingUpload, titleVisibility: .visible) {
            Button("Upload and select custom bell") {
                guard let clip = audio.clip else { return }
                Task { await bike.upload(clip) }
            }
        } message: {
            Text("Keep the bike parked and awake and Sjel open during the transfer. This overwrites that sound slot. The built-in Bell, Sonar, and Party sounds remain available.")
        }
        .confirmationDialog("Change the motor-assist cutoff?", isPresented: $confirmingProfile,
                            titleVisibility: .visible, presenting: pendingProfile) { profile in
            Button("Apply \(profile.title)") {
                Task { await bike.changeAssistProfile(to: profile) }
            }
        } message: { profile in
            Text("Apply \(profile.title) only if this factory profile is legal for your bike where you ride. You can still pedal faster than the assist cutoff.")
        }
        .confirmationDialog("Forget owner key?", isPresented: $confirmingForgetKey, titleVisibility: .visible) {
            Button("Forget owner key", role: .destructive) {
                do {
                    try VanMoofKeychain.forget()
                    bike.close()
                    localError = nil
                    hasKey = false
                } catch { localError = error.localizedDescription }
            }
        } message: {
            Text("This removes the bike’s encryption key from this iPhone’s Keychain. You will need to re-enter it to reconnect.")
        }
        .onChange(of: bike.progress != nil) { _, uploading in
            if uploading {
                previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else { restoreIdleTimer() }
        }
        .onChange(of: audioInUse) { _, playing in if playing { audio.stop() } }
        .onChange(of: scenePhase) { _, phase in if phase == .background { leave() } }
        .toolbar {
            if hasKey {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Forget owner key", systemImage: "trash", role: .destructive) {
                            confirmingForgetKey = true
                        }
                        .disabled(bike.link.scanning || bike.busy)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Bike options")
                }
            }
        }
    }

    private var connection: some View {
        Section {
            if !hasKey {
                SecureField("Encryption key (32 hex characters)", text: $hex)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("User key ID", text: $keyID)
                    .keyboardType(.numberPad)
                Button("Save owner key to Keychain") {
                    do {
                        try VanMoofKeychain.save(VanMoofOwnerKey(hex: hex, id: keyID))
                        clearKeyEntry()
                        localError = nil
                        hasKey = true
                    } catch { localError = error.localizedDescription }
                }
                .disabled(hex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || keyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else if bike.link.connected {
                if let settings = bike.settings {
                    LabeledContent("Bike firmware", value: settings.firmware)
                    if let shifter = settings.shifter { LabeledContent("E-shifter firmware", value: shifter) }
                    if let battery = settings.battery { LabeledContent("Battery", value: "\(battery)%") }
                }
                Button("Refresh from bike") { Task { await bike.refresh() } }
                    .disabled(bike.busy)
                Button("Disconnect") { bike.close() }
                    .disabled(bike.busy)
                if bike.busy && bike.progress == nil { ProgressView("Reading or applying settings…") }
            } else if bike.busy {
                ProgressView("Connecting to bike…")
            } else {
                Button(bike.link.scanning ? "Scanning…" : "Scan for my bike", systemImage: "dot.radiowaves.left.and.right") {
                    localError = nil
                    bike.scan()
                }
                .disabled(bike.link.scanning)
                ForEach(bike.link.nearby) { candidate in
                    Button(candidate.name) { Task { await bike.connect(to: candidate.id) } }
                }
            }
        } header: {
            Text("Bike connection")
        } footer: {
            if hasKey {
                Text("Wake your bike, close other bike apps, and select your S3 or X3 from the scan.")
            } else {
                Text("Enter the encryption key and userKeyId from your own bike’s export, not its unlock PIN. Sjel stores them only in this iPhone’s Keychain and never signs in to VanMoof.")
            }
        }
    }

    private func shifting(_ settings: VanMoofBike.Settings) -> some View {
        Section {
            if let mode = settings.shiftMode {
                Menu {
                    ForEach(VanMoofShiftMode.allCases, id: \.self) { option in
                        Button(option.title) { Task { await bike.changeShiftMode(to: option) } }
                            .disabled(mode == option)
                    }
                } label: {
                    LabeledContent("Mode", value: mode.title)
                }
                .disabled(bike.busy)
            } else {
                Text("Mode unavailable. Refresh to check for a supported electronic shifter.")
                    .foregroundStyle(SjelText.secondary)
            }
        } header: {
            Text("Gear shifting")
        } footer: {
            Text("In Manual, double-press Boost to shift up. Hold Bell and double-press Boost to shift down. Set the mode while parked.")
        }
    }

    private func assist(_ settings: VanMoofBike.Settings) -> some View {
        Section {
            ForEach(VanMoofAssistProfile.allCases, id: \.self) { option in
                let selected = settings.assist?.active == option
                Button {
                    pendingProfile = option
                    confirmingProfile = true
                } label: {
                    HStack {
                        Text(option.title)
                        Spacer()
                        if selected { Image(systemName: "checkmark") }
                    }
                }
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .disabled(selected || bike.busy || !settings.supportsAssistWrites || settings.assist?.locked != false)
            }
            if settings.assist?.locked == true {
                Text("Locked by the bike’s firmware.").foregroundStyle(SjelText.secondary)
            } else if !settings.supportsAssistWrites {
                Text("This connection does not support changing the assist cutoff.").foregroundStyle(SjelText.secondary)
            } else if settings.assist == nil {
                Text("Current profile not confirmed. Refresh from the bike.").foregroundStyle(SjelText.secondary)
            } else if settings.assist?.active == nil {
                Text("The bike reports a legacy profile. Choose a factory profile to replace it.").foregroundStyle(SjelText.secondary)
            }
        } header: {
            Text("Motor assist cutoff")
        } footer: {
            Text("Factory region profiles only. The bike can reject a change.")
        }
    }

    private func bell(_ settings: VanMoofBike.Settings) -> some View {
        Section {
            Menu {
                ForEach(VanMoofBell.allCases, id: \.self) { tone in
                    Button(tone.title) { Task { await bike.changeBell(to: tone) } }
                        .disabled(settings.bell == tone)
                }
            } label: {
                LabeledContent("Bike bell", value: settings.bell?.title ?? "Not confirmed")
            }
            .disabled(bike.busy)
            Button("Restore built-in Bell") { Task { await bike.changeBell(to: .factoryDefault) } }
                .disabled(bike.busy || settings.bell == .factoryDefault)
            if settings.supportsUpload {
                Button("Choose audio file", systemImage: "folder") { choosingClip = true }
                    .disabled(bike.busy || audio.busy || audio.recording)
                if audio.recording {
                    Button("Stop recording", systemImage: "stop.circle", action: audio.stopRecording)
                } else {
                    Button("Record a clip", systemImage: "mic", action: audio.startRecording)
                        .disabled(bike.busy || audio.busy || audioInUse)
                }
                if audio.busy { ProgressView("Preparing audio…") }
                if let title = audio.title {
                    LabeledContent("Clip", value: title)
                    Button("Preview on iPhone", systemImage: "play.circle", action: audio.preview)
                        .disabled(bike.busy || audio.busy || audio.recording || audioInUse)
                    Button("Upload to bike", systemImage: "arrow.up.circle") { confirmingUpload = true }
                        .disabled(bike.busy || audio.busy || audio.recording)
                }
                if let progress = bike.progress { ProgressView(value: progress) { Text("Sending bell… Stay near the bike.") } }
            } else {
                Text("This connection does not expose custom audio upload.").foregroundStyle(SjelText.secondary)
            }
            if let message = audio.message { Text(message).font(.footnote) }
        } header: {
            Text("Bell sounds")
        } footer: {
            Text("Clips can be up to five seconds. Upload replaces Foghorn / Ping. Restoring the built-in Bell switches to an untouched sound, not back to the previous Foghorn / Ping file.")
            if audioInUse { Text("Recording and preview are paused while Soundscape or an alarm is active.") }
        }
    }

    private func clearKeyEntry() { hex = ""; keyID = "" }

    private func restoreIdleTimer() {
        guard let previousIdleTimer else { return }
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
        self.previousIdleTimer = nil
    }

    private func leave() {
        restoreIdleTimer()
        clearKeyEntry()
        audio.stop()
        bike.close()
    }
}
