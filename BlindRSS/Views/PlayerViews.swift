// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftUI
import UIKit

/// The podcast player: a mini player bar with every desktop player control
/// (gui/player.py), so playback never takes over the screen. Desktop
/// controls map to: position slider, back and forward, Play/Pause, Stop,
/// Playback Speed, Chapters (with previous, next, and chapter link), Cast
/// (AirPlay), Volume, and the Play Queue commands. Progress, speed, and
/// chapters are VoiceOver-adjustable: swipe up or down changes the value,
/// and the value is spoken in words (techniques: Adjustable Action,
/// Accessibility Value). It starts as one compact row (title, time, back,
/// Play/Pause, forward); All player controls expands it to the full set.
struct MiniPlayerView: View {
    @Environment(AudioPlayer.self) private var player
    @AppStorage("seekInterval") private var seekInterval = 30.0
    @State private var showingQueue = false
    @State private var showingEqualizer = false
    @State private var showingJump = false
    @State private var jumpText = ""
    @State private var jumpError = ""
    /// Compact by default: the full player took about a fifth of an
    /// iPhone screen on every view, and more beside the search keyboard.
    @AppStorage("miniPlayerExpanded") private var expanded = false
    /// Slider position while dragging; seeking every drag tick stalls AVPlayer.
    @State private var scrubTime: Double?

    var body: some View {
        let chapters = player.chapters
        let chapterIndex = player.chapterIndex(in: chapters)
        let chapterTitle = chapterIndex.map { chapters[$0].title }
        let seconds = Int(seekInterval)
        VStack(spacing: 2) {
            HStack(alignment: .top, spacing: 0) {
                if expanded {
                    // Title and position (desktop title label, slider, and time).
                    positionElement(chapterTitle: chapterTitle, seconds: seconds) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(player.currentTitle)
                                .font(.subheadline)
                                .lineLimit(2)
                            Slider(value: Binding(get: { scrubTime ?? min(player.currentTime, max(player.duration, 1)) },
                                                  set: { scrubTime = $0 }),
                                   in: 0...max(player.duration, 1)) { editing in
                                if !editing, let scrubTime {
                                    player.seek(to: scrubTime)
                                    self.scrubTime = nil
                                }
                            }
                            .accessibilityLabel("Position")
                            HStack {
                                Text(AudioPlayer.formatTime(player.currentTime))
                                Spacer()
                                if let chapterTitle {
                                    Text(chapterTitle).lineLimit(2)
                                    Spacer()
                                }
                                Text(AudioPlayer.formatTime(player.duration))
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    // Compact bar, one row high: title and time, then back,
                    // Play/Pause, and forward. The rest is one tap away.
                    positionElement(chapterTitle: chapterTitle, seconds: seconds) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(player.currentTitle)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text("\(AudioPlayer.formatTime(player.currentTime)) / \(AudioPlayer.formatTime(player.duration))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    controlButton("Back \(seconds) seconds", systemImage: symbol("gobackward", seconds)) {
                        player.seek(by: -seekInterval)
                    }
                    .frame(width: 48)
                    controlButton(player.isPlaying ? "Pause" : "Play",
                                  systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                        player.togglePlayPause()
                    }
                    .frame(width: 48)
                    controlButton("Forward \(seconds) seconds", systemImage: symbol("goforward", seconds)) {
                        player.seek(by: seekInterval)
                    }
                    .frame(width: 48)
                }
                // Outside the if, so VoiceOver focus stays on it when the
                // player grows or shrinks.
                Button {
                    expanded.toggle()
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.up")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(expanded ? "Fewer player controls" : "All player controls")
                .accessibilityHint(expanded ? "Shrinks the player to one row."
                                            : "Shows stop, speed, chapters, AirPlay, and more player controls.")
            }

            if expanded {
                HStack(spacing: 0) {
                    controlButton("Back \(seconds) seconds", systemImage: symbol("gobackward", seconds)) {
                        player.seek(by: -seekInterval)
                    }
                    controlButton(player.isPlaying ? "Pause" : "Play",
                                  systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                        player.togglePlayPause()
                    }
                    controlButton("Forward \(seconds) seconds", systemImage: symbol("goforward", seconds)) {
                        player.seek(by: seekInterval)
                    }
                    controlButton("Back 60 seconds", systemImage: symbol("gobackward", 60)) {
                        player.seek(by: -60)
                    }
                    controlButton("Forward 60 seconds", systemImage: symbol("goforward", 60)) {
                        player.seek(by: 60)
                    }
                    controlButton("Jump to Time", systemImage: "clock.arrow.circlepath") {
                        jumpError = ""
                        showingJump = true
                    }
                    controlButton("Stop", systemImage: "stop.fill") {
                        player.stop()
                        Announcer.announce("Stopped.")
                    }

                    Menu {
                        Button { player.changeRate(by: 0.1) } label: { Label("Faster", systemImage: "hare") }
                        Button { player.changeRate(by: -0.1) } label: { Label("Slower", systemImage: "tortoise") }
                        Button { player.setRate(1) } label: { Label("Normal Speed", systemImage: "arrow.uturn.backward") }
                        Section("Presets") {
                            ForEach(AudioPlayer.speedSteps, id: \.self) { step in
                                Button { player.setRate(step) } label: {
                                    let text = step.formatted(.number.precision(.fractionLength(0...2))) + "×"
                                    if step == player.rate { Label(text, systemImage: "checkmark") } else { Text(text) }
                                }
                            }
                        }
                    } label: {
                        Text(player.formattedRate)
                            .font(.footnote.bold())
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityLabel("Playback speed")
                    .accessibilityValue(player.formattedRate)
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: player.changeRate(by: 0.1)
                        case .decrement: player.changeRate(by: -0.1)
                        @unknown default: break
                        }
                    }
                    .accessibilityHint("Opens speed choices. Adjusts speed by a tenth.")

                    Menu {
                        Button { player.jumpChapter(by: -1) } label: { Label("Previous Chapter", systemImage: "backward.end") }
                        Button { player.jumpChapter(by: 1) } label: { Label("Next Chapter", systemImage: "forward.end") }
                        if let chapterIndex, let href = chapters[chapterIndex].href, let url = URL(string: href) {
                            Link(destination: url) { Label("Open Chapter Link", systemImage: "link") }
                        }
                        Section("Chapters") {
                            ForEach(Array(chapters.enumerated()), id: \.element.id) { index, chapter in
                                Button { player.seek(to: chapter.start) } label: {
                                    let text = "\(AudioPlayer.formatTime(chapter.start)) \(chapter.title)"
                                    if index == chapterIndex { Label(text, systemImage: "checkmark") } else { Text(text) }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "list.bullet")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(chapters.isEmpty)
                    .accessibilityLabel("Chapters")
                    .accessibilityValue(chapterTitle ?? (chapters.isEmpty ? "None" : "Before the first chapter"))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: player.jumpChapter(by: 1)
                        case .decrement: player.jumpChapter(by: -1)
                        @unknown default: break
                        }
                    }
                    .accessibilityHint("Opens the chapter list. Moves to the next or previous chapter.")

                    // Desktop Cast button: AirPlay covers casting on iOS.
                    AirPlayRouteView()
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityLabel("AirPlay and output devices")

                    // Google Cast (research 0.1.13): Google's default
                    // media receiver needs no owner application id.
                    CastButtonView()
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityLabel("Google Cast")

                    // While casting, the existing Play/Pause, seek,
                    // slider, and Stop controls drive the receiver;
                    // this stops the cast itself (issue #21).
                    if player.isCasting {
                        controlButton("Stop Casting", systemImage: "stop.circle") {
                            player.stop()
                        }
                        .accessibilityHint("Stops playback on the Cast device and on this device.")
                    }

                    Menu {
                        Section("Sound") {
                            Button { showingEqualizer = true } label: { Label("Equalizer", systemImage: "slider.vertical.3") }
                            Toggle(isOn: Binding(get: { player.skipSilence }, set: { player.skipSilence = $0 })) {
                                Label("Skip Silence", systemImage: "waveform.badge.minus")
                            }
                        }
                        Section("Volume \(Int((player.volume * 100).rounded())) percent") {
                            Button { player.adjustVolume(by: 0.05) } label: { Label("Volume Up", systemImage: "speaker.wave.3") }
                            Button { player.adjustVolume(by: -0.05) } label: { Label("Volume Down", systemImage: "speaker.wave.1") }
                        }
                        Section("Play Queue, \(player.queue.count) items") {
                            Button { player.playNextInQueue() } label: { Label("Play Next in Queue", systemImage: "forward.fill") }
                            Button { player.playPreviousInQueue() } label: { Label("Play Previous in Queue", systemImage: "backward.fill") }
                            Button { showingQueue = true } label: { Label("Open Play Queue", systemImage: "list.number") }
                        }
                        Menu {
                            Button("Off") { player.sleepTimerSeconds = nil }
                            Button("15 minutes") { player.sleepTimerSeconds = 900 }
                            Button("30 minutes") { player.sleepTimerSeconds = 1800 }
                            Button("60 minutes") { player.sleepTimerSeconds = 3600 }
                            Button("End of episode") { player.sleepTimerSeconds = max(1, player.duration - player.currentTime) }
                        } label: {
                            Label("Sleep Timer", systemImage: "moon.zzz")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityLabel("More player controls")
                    .accessibilityHint("Equalizer, skip silence, volume, play queue, and sleep timer.")
                }
            }
        }
        // Fluid width: the controls span the window at every screen size.
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.bar)
        .sheet(isPresented: $showingQueue) {
            PlayQueueView()
        }
        .sheet(isPresented: $showingEqualizer) {
            EqualizerView()
        }
        .sheet(isPresented: $showingJump) {
            NavigationStack {
                Form {
                    Section {
                        TextField("Time", text: $jumpText)
                            .accessibilityLabel("Jump to time")
                            .accessibilityHint("Enter time as hours:minutes:seconds, minutes:seconds or seconds.")
                            .textContentType(.none)
                            .keyboardType(.numbersAndPunctuation)
                        if !jumpError.isEmpty {
                            Text(jumpError).foregroundStyle(.red)
                        }
                    } header: {
                        Text("Jump to Time")
                    }
                    Section {
                        Button("Go") {
                            if let target = AudioPlayer.parseJumpTime(jumpText) {
                                player.seek(to: target)
                                Announcer.announce("Jumped to \(AudioPlayer.formatTime(target)).")
                                showingJump = false
                            } else {
                                jumpError = "Invalid time. Use e.g. 1:23:45, 1:23 or 90."
                            }
                        }
                        .accessibilityLabel("Go")
                    }
                }
                .navigationTitle("Jump to Time")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingJump = false }
                            .accessibilityLabel("Cancel jump to time")
                    }
                }
            }
        }
    }

    /// Title and position as one VoiceOver element, in both sizes: swipe
    /// up or down seeks by the seek interval.
    private func positionElement<Content: View>(chapterTitle: String?, seconds: Int,
                                                @ViewBuilder content: () -> Content) -> some View {
        let base = chapterTitle.map { "\(player.formattedPosition), chapter \($0)" } ?? player.formattedPosition
        let value = player.isCasting
            ? "\(base), casting to \(player.castDeviceName ?? "Cast device")"
            : base
        return content()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(player.currentTitle)
            .accessibilityValue(value)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: player.seek(by: seekInterval)
                case .decrement: player.seek(by: -seekInterval)
                @unknown default: break
                }
            }
            .accessibilityHint("Adjusts playback position by \(seconds) seconds.")
    }

    private func controlButton(_ label: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .accessibilityLabel(label)
    }

    /// "gobackward.30" when that symbol exists, else the plain arrow.
    private func symbol(_ base: String, _ seconds: Int) -> String {
        let named = "\(base).\(seconds)"
        return UIImage(systemName: named) != nil ? named : base
    }
}

/// Equalizer (desktop Open Equalizer, Ctrl+Shift+E): on or off, presets
/// (libVLC's built-in list plus saved ones), preamp, and ten bands. It
/// shapes streamed and downloaded episodes alike.
struct EqualizerView: View {
    @Environment(AudioPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var presetName = ""

    var body: some View {
        let isUserPreset = player.userPresets.contains { $0.name == player.equalizer.preset }
        NavigationStack {
            Form {
                Section {
                    Toggle("Equalizer", isOn: Binding(get: { player.equalizer.enabled },
                                                      set: { player.equalizer.enabled = $0 }))
                    Toggle("Skip Silence", isOn: Binding(get: { player.skipSilence }, set: { player.skipSilence = $0 }))
                        .accessibilityHint("Plays quickly through silent parts of episodes.")
                }

                Section {
                    Menu {
                        Section("Built-in") {
                            ForEach(EqualizerPreset.builtIn, id: \.name) { preset in
                                presetButton(preset)
                            }
                        }
                        if !player.userPresets.isEmpty {
                            Section("Saved") {
                                ForEach(player.userPresets, id: \.name) { preset in
                                    presetButton(preset)
                                }
                            }
                        }
                    } label: {
                        LabeledContent("Preset", value: player.equalizer.preset ?? "Custom")
                    }
                    .accessibilityHint("Applies a set of band levels.")
                    Text("Preset name")
                        .accessibilityHidden(true)
                    TextField("Preset name", text: $presetName)
                        .accessibilityLabel("Preset name")
                    Button("Save as Preset") {
                        player.saveUserPreset(named: presetName)
                        presetName = ""
                    }
                    .disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityHint("Saves the current levels under the preset name.")
                    if isUserPreset, let name = player.equalizer.preset {
                        Button("Delete Preset \(name)", role: .destructive) { player.deleteUserPreset(named: name) }
                    }
                    Button("Reset to Flat") {
                        player.applyPreset(EqualizerPreset.builtIn[0])
                    }
                } header: {
                    Text("Presets").accessibilityAddTraits(.isHeader)
                }

                Section {
                    gainSlider("Preamp", value: Binding(get: { player.equalizer.preamp },
                                                        set: { value in edit { $0.preamp = value } }))
                    ForEach(EqualizerSettings.frequencies.indices, id: \.self) { index in
                        gainSlider(EqualizerSettings.label(for: EqualizerSettings.frequencies[index]),
                                   value: Binding(get: { player.equalizer.bands[index] },
                                                  set: { value in edit { $0.bands[index] = value } }))
                    }
                } header: {
                    Text("Bands").accessibilityAddTraits(.isHeader)
                }
            }
            .navigationTitle("Equalizer")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityLabel("Done with Equalizer")
                }
            }
        }
    }

    private func presetButton(_ preset: EqualizerPreset) -> some View {
        Button { player.applyPreset(preset) } label: {
            if preset.name == player.equalizer.preset { Label(preset.name, systemImage: "checkmark") } else { Text(preset.name) }
        }
    }

    /// Moving a slider turns the equalizer on and makes the levels custom,
    /// so a change is always heard.
    private func edit(_ change: (inout EqualizerSettings) -> Void) {
        var settings = player.equalizer
        change(&settings)
        settings.enabled = true
        settings.preset = nil
        player.equalizer = settings
    }

    private func gainSlider(_ name: String, value: Binding<Float>) -> some View {
        let decibels = value.wrappedValue.formatted(.number.precision(.fractionLength(0...1)))
        return VStack(alignment: .leading) {
            Text("\(name): \(decibels) dB")
                .accessibilityHidden(true)
            Slider(value: value, in: EqualizerSettings.gainRange, step: 1)
                .accessibilityLabel(name)
                .accessibilityValue("\(decibels) decibels")
        }
    }
}

/// Play Queue (desktop Open Play Queue, Ctrl+Shift+C). Each row's actions
/// are offered as touch swipes and as VoiceOver actions alike.
struct PlayQueueView: View {
    @Environment(AudioPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if player.queue.isEmpty {
                    ContentUnavailableView("Play Queue Is Empty", systemImage: "list.number",
                                           description: Text("Add episodes with the Add to Play Queue action."))
                } else {
                    List(player.queue) { queued in
                        Text(queued.title)
                            .frame(minHeight: 44, alignment: .leading)
                            .touchSwipeActions(edge: .leading) {
                                Button { player.play(article: queued); player.dequeue(queued) } label: {
                                    Label("Play Now", systemImage: "play.fill")
                                }
                                .tint(.green)
                            }
                            .touchSwipeActions(edge: .trailing) {
                                Button(role: .destructive) { player.dequeue(queued) } label: {
                                    Label("Remove", systemImage: "minus.circle")
                                }
                            }
                            .accessibilityHint("Shows queue actions.")
                            .accessibilityAction { player.play(article: queued); player.dequeue(queued) } label: {
                                Label("Play Now", systemImage: "play.fill")
                            }
                            .accessibilityAction { player.dequeue(queued) } label: {
                                Label("Remove from Queue", systemImage: "minus.circle")
                            }
                            .accessibilityAction { player.moveInQueue(queued, up: true) } label: {
                                Label("Move Up", systemImage: "arrow.up")
                            }
                            .accessibilityAction { player.moveInQueue(queued, up: false) } label: {
                                Label("Move Down", systemImage: "arrow.down")
                            }
                    }
                }
            }
            .navigationTitle("Play Queue")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityLabel("Done with Play Queue")
                }
                if !player.queue.isEmpty {
                    ToolbarItem(placement: .destructiveAction) {
                        Button("Clear Queue", role: .destructive) { player.clearQueue() }
                            .accessibilityHint("Removes every item from the play queue.")
                    }
                }
            }
        }
    }
}
