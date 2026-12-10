// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import GoogleCast
import SwiftUI
import UIKit

/// Google Cast playback control (issue #21). The 0.1.12 audit held
/// casting for "the owner's Cast application id"; the research found
/// Google's own iOS sender guide initializes the Cast context with
/// kGCKDefaultMediaReceiverApplicationID — Google's Default Media
/// Receiver (CC1AD845), which any sender app may use with no developer
/// registration. Media casting therefore ships with no owner
/// credential. A custom receiver would still need a registered
/// application id; nothing here needs one.
///
/// Transport: the GoogleCast sender SDK already linked by the app
/// (SRGSSR/google-cast-sdk packaging of Google's official binary)
/// carries the full Default Media Receiver session — load with a start
/// position, play, pause, seek, stop, and a media status with position,
/// duration, and player state. This service bridges that session into
/// the local player: handoff happens at the current timestamp and
/// local playback pauses only when the receiver confirms the load
/// (status polled for up to 12 s, as on desktop). While casting, the
/// player's Play/Pause, slider, seek buttons, and Stop route to the
/// receiver and the shown position follows the receiver's status.
/// Downloads and header-protected or loopback URLs reach the receiver
/// through the scoped CastRelayServer; plain public URLs load direct.
/// A failed handoff, a receiver stop, or a lost session leaves local
/// playback recoverable at the last confirmed position, announced.
enum CastService {
    /// The player whose media is handed to a Cast session and whose
    /// controls route to the receiver while casting. Set by the app
    /// root, which owns the AudioPlayer instance.
    static weak var player: AudioPlayer?

    private static var didSetup = false
    private static let machine = CastHandoffMachine()
    private static var relay: CastRelayServer?
    /// The connected Cast session while casting (or handing off).
    private static var session: GCKCastSession?
    private static var deviceName: String?
    /// The article a pending handoff would put on the receiver.
    private static var pendingArticle: Article?
    private static var loadTask: Task<Void, Never>?
    private static var pollTask: Task<Void, Never>?
    /// Bumped whenever a handoff or session ends, so a poll belonging
    /// to an older one backs out instead of touching the new state.
    private static var generation = 0
    /// Consecutive polls with no media status from the receiver.
    private static var silentPolls = 0

    /// True while the receiver owns playback (load confirmed).
    static var isActive: Bool { machine.isActive }
    /// True while a load is waiting for the receiver to confirm.
    static var isHandingOff: Bool { machine.isHandingOff }
    /// True from load sent until the session ends or fails.
    static var isCasting: Bool { machine.isCasting }

    static func setup() {
        guard !didSetup else { return }
        didSetup = true
        let criteria = GCKDiscoveryCriteria(applicationID: kGCKDefaultMediaReceiverApplicationID)
        let options = GCKCastOptions(discoveryCriteria: criteria)
        GCKCastContext.setSharedInstanceWith(options)
        GCKCastContext.sharedInstance().sessionManager.add(CastSessionListener.shared)
    }

    /// Sends the player's current media to a freshly started session.
    /// With nothing loaded the session stays idle and the listener is
    /// told, instead of the old silent no-op.
    @MainActor
    static func castCurrentMedia(to castSession: GCKCastSession) {
        guard let player, let article = player.currentArticle else {
            Announcer.announce("Nothing is loaded to cast. Play an episode first, then choose Google Cast.")
            return
        }
        handoff(article: article, position: player.currentTime,
                autoplay: player.isPlaying, to: castSession)
    }

    /// Hands a newly chosen episode to the connected receiver (the
    /// player calls this from `play` while a session is up). The new
    /// episode starts at its resume position and plays. Returns false
    /// when no session is connected, so the caller plays locally.
    @MainActor
    @discardableResult
    static func handoffNewArticle(_ article: Article, position: TimeInterval) -> Bool {
        guard let session else { return false }
        handoff(article: article, position: position, autoplay: true, to: session)
        return true
    }

    /// Routes Play/Pause to the receiver. True when handled there.
    @MainActor
    @discardableResult
    static func routePlayPause() -> Bool {
        guard machine.isActive, let client = session?.remoteMediaClient else { return false }
        if machine.isPlaying {
            _ = client.pause()
        } else {
            _ = client.play()
        }
        machine.updateStatus(position: machine.position, duration: machine.duration,
                             isPlaying: !machine.isPlaying)
        player?.syncCastStatus(position: machine.position, duration: machine.duration,
                               isPlaying: machine.isPlaying)
        Announcer.announce(machine.isPlaying
            ? "Playing on \(deviceName ?? "Cast device")."
            : "Paused on \(deviceName ?? "Cast device").")
        return true
    }

    /// Routes a seek to the receiver. True when handled there.
    @MainActor
    @discardableResult
    static func routeSeek(to seconds: TimeInterval) -> Bool {
        guard machine.isActive, let client = session?.remoteMediaClient else { return false }
        let target = CastPosition.clamped(seconds, duration: machine.duration)
        let seekOptions = GCKMediaSeekOptions()
        seekOptions.interval = target
        seekOptions.relative = false
        _ = client.seek(with: seekOptions)
        machine.updateStatus(position: target, duration: machine.duration,
                             isPlaying: machine.isPlaying)
        player?.syncCastStatus(position: target, duration: machine.duration,
                               isPlaying: machine.isPlaying)
        return true
    }

    /// Stops receiver playback and tears the handoff down. The local
    /// player's own stop then unloads its item, as before. True when
    /// a cast was in progress.
    @MainActor
    @discardableResult
    static func routeStop() -> Bool {
        guard machine.isCasting else { return false }
        if machine.isActive {
            _ = session?.remoteMediaClient?.stop()
        }
        teardownSession()
        return true
    }

    // MARK: Handoff

    /// Loads one episode on the receiver at `position`. Local audio
    /// keeps playing until the receiver confirms; only then is the
    /// local player paused (same episode) or swapped (new episode),
    /// so any failure leaves it exactly where it was.
    @MainActor
    private static func handoff(article: Article, position: TimeInterval,
                                autoplay: Bool, to castSession: GCKCastSession) {
        // A new load supersedes any handoff or session in progress:
        // stop the old receiver media first, then tear down locally.
        if machine.isActive {
            _ = castSession.remoteMediaClient?.stop()
        }
        loadTask?.cancel()
        pollTask?.cancel()
        stopRelay()
        machine.abandon()
        generation += 1
        let gen = generation
        guard CastService.player != nil, let client = castSession.remoteMediaClient else {
            failBeforeLoad(article: article, position: position,
                           reason: "no Cast media client is available")
            return
        }

        let local = DownloadService.localURL(for: article)
        let remote = article.mediaURL.flatMap { URL(string: $0) }
        // No iOS episode source attaches headers today (local playback
        // sends none either); the relay still carries the headers
        // slot desktop parity needs for loopback URLs, held in memory
        // for this session only and never sent to the receiver.
        let headers = castHeaders()
        guard let source = CastURLClassifier.classify(
            localFileURL: local, remoteURL: remote, headers: headers) else {
            failBeforeLoad(article: article, position: position,
                           reason: "this episode has no playable media")
            return
        }

        var loadURL: URL
        switch source {
        case .publicRemote(let url):
            loadURL = url
        case .localFile, .remoteViaRelay:
            guard let relayServer = CastRelayServer(source: source) else {
                failBeforeLoad(article: article, position: position,
                               reason: "the downloaded file is not readable")
                return
            }
            do {
                loadURL = try relayServer.start()
            } catch {
                failBeforeLoad(article: article, position: position,
                               reason: "this device has no LAN address the receiver can reach")
                return
            }
            relay = relayServer
        }

        let metadata = GCKMediaMetadata(metadataType: .generic)
        metadata.setString(article.title, forKey: kGCKMetadataKeyTitle)
        if let feedTitle = article.feed?.title {
            metadata.setString(feedTitle, forKey: kGCKMetadataKeySubtitle)
        }
        let info = GCKMediaInformationBuilder(contentURL: loadURL)
        info.streamType = .buffered
        info.metadata = metadata
        let options = GCKMediaLoadOptions()
        options.autoplay = autoplay
        options.playPosition = CastPosition.clamped(position, duration: 0)

        session = castSession
        deviceName = castSession.device.friendlyName ?? "Cast device"
        pendingArticle = article
        guard machine.begin(position: position,
                            now: Date().timeIntervalSince1970) else {
            stopRelay()
            session = nil
            pendingArticle = nil
            failBeforeLoad(article: article, position: position,
                           reason: "Casting is already starting")
            return
        }
        _ = client.loadMedia(info.build(), with: options)
        loadTask = Task { await confirmLoad(client: client, url: loadURL, generation: gen) }
    }

    /// Headers the app itself would send for this episode's media.
    /// Empty today: AVPlayer playback attaches none, so no episode
    /// counts as header-protected on iOS yet. Kept as the one seam a
    /// future protected source uses; values stay in memory here and
    /// in the relay only.
    @MainActor
    private static func castHeaders() -> [String: String] {
        [:]
    }

    /// Polls the receiver status until it confirms the load (desktop
    /// waits for PLAYING, PAUSED, or BUFFERING within 12 s) or the
    /// deadline passes. Confirmation pauses or swaps the local
    /// player; failure leaves it untouched.
    @MainActor
    private static func confirmLoad(client: GCKRemoteMediaClient, url: URL,
                                    generation gen: Int) async {
        while !Task.isCancelled, gen == generation, machine.isHandingOff {
            if machine.expire(now: Date().timeIntervalSince1970) {
                failLoad(reason: "the receiver did not confirm the load in time")
                return
            }
            if let status = client.mediaStatus, statusConfirmsLoad(status, url: url) {
                confirmHandoff(status: status, client: client)
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// A status confirms when it is in a loaded state and is not
    /// plainly the previous item's leftover status.
    @MainActor
    private static func statusConfirmsLoad(_ status: GCKMediaStatus, url: URL) -> Bool {
        switch status.playerState {
        case .playing, .paused, .buffering:
            break
        case .idle, .unknown:
            return false
        @unknown default:
            return false
        }
        if let loaded = status.mediaInformation?.contentURL {
            return loaded == url
        }
        return true
    }

    @MainActor
    private static func confirmHandoff(status: GCKMediaStatus,
                                       client: GCKRemoteMediaClient) {
        loadTask = nil
        guard let player, let article = pendingArticle else {
            machine.failLoad()
            stopRelay()
            session = nil
            generation += 1
            return
        }
        let state = status.playerState
        let playing = state == .playing
        let receiverPosition = CastPosition.clamped(
            status.streamPosition.isFinite ? status.streamPosition : machine.handoffPosition,
            duration: status.mediaInformation?.streamDuration ?? 0)
        machine.confirmLoad(position: receiverPosition,
                            duration: status.mediaInformation?.streamDuration ?? 0,
                            isPlaying: playing)
        if player.currentArticle?.id == article.id {
            // Same episode: its item is still loaded locally, paused
            // in place until the receiver owns playback.
            player.pauseForCastHandoff()
        } else {
            player.beginCastItem(article: article, position: receiverPosition)
        }
        pendingArticle = nil
        player.setCastState(deviceName: deviceName)
        player.syncCastStatus(position: machine.position, duration: machine.duration,
                              isPlaying: machine.isPlaying)
        silentPolls = 0
        startPolling(client: client)
        Announcer.announce("Casting \(article.title) to \(deviceName ?? "Cast device") from \(AudioPlayer.formatTime(machine.position)).")
    }

    /// While casting, mirrors receiver status into the player once a
    /// second (position, duration, playing), saves progress through
    /// the shared saver, and notices a receiver that stopped the
    /// media or stopped answering.
    @MainActor
    private static func startPolling(client: GCKRemoteMediaClient) {
        pollTask?.cancel()
        let gen = generation
        pollTask = Task {
            while !Task.isCancelled, gen == generation, machine.isActive {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, gen == generation, machine.isActive else { return }
                guard let status = client.mediaStatus else {
                    silentPolls += 1
                    if silentPolls >= 3 {
                        finishCastAfterReceiverEnded(
                            "Casting ended. \(spokenTitle()) is paused on this device at \(AudioPlayer.formatTime(machine.recoverPosition)).")
                    }
                    continue
                }
                silentPolls = 0
                if status.playerState == .idle, machine.isPlaying {
                    machine.updateStatus(position: status.streamPosition,
                                         duration: status.mediaInformation?.streamDuration ?? 0,
                                         isPlaying: false)
                    finishCastAfterReceiverEnded(
                        "Casting stopped on \(deviceName ?? "Cast device"). \(spokenTitle()) is paused on this device at \(AudioPlayer.formatTime(machine.recoverPosition)).")
                    return
                }
                machine.updateStatus(
                    position: status.streamPosition,
                    duration: status.mediaInformation?.streamDuration ?? 0,
                    isPlaying: status.playerState == .playing)
                player?.syncCastStatus(position: machine.position,
                                       duration: machine.duration,
                                       isPlaying: machine.isPlaying)
            }
        }
    }

    // MARK: Failure and session end

    /// The load never reached the receiver. Local playback was never
    /// paused, so it simply continues; a new episode that was meant
    /// for the receiver starts on this device instead.
    @MainActor
    private static func failLoad(reason: String) {
        let wasNewItem = pendingArticle != nil
            && pendingArticle?.id != player?.currentArticle?.id
        let article = pendingArticle
        let position = machine.handoffPosition
        _ = machine.finish()
        stopRelay()
        session = nil
        generation += 1
        loadTask = nil
        pollTask?.cancel()
        pollTask = nil
        pendingArticle = nil
        player?.setCastState(deviceName: nil)
        if wasNewItem, let article {
            Announcer.announce("Casting failed: \(reason). Playing on this device instead.")
            player?.playOnThisDevice(article: article, resumeAt: position)
        } else {
            Announcer.announce("Casting failed: \(reason). \(spokenTitle()) stays on this device at \(AudioPlayer.formatTime(position)).")
        }
    }

    /// Failure before any load was sent (no client, no media, no LAN
    /// address). Same recovery as `failLoad`, without a machine state.
    @MainActor
    private static func failBeforeLoad(article: Article, position: TimeInterval,
                                       reason: String) {
        if let player, player.currentArticle?.id != article.id {
            Announcer.announce("Casting failed: \(reason). Playing on this device instead.")
            player.playOnThisDevice(article: article, resumeAt: position)
        } else {
            Announcer.announce("Casting failed: \(reason). \(spokenTitle()) stays on this device at \(AudioPlayer.formatTime(CastPosition.clamped(position, duration: 0))).")
        }
    }

    /// The receiver stopped the media or stopped answering while the
    /// session itself may still be up. Local playback recovers at the
    /// last confirmed position, paused.
    @MainActor
    private static func finishCastAfterReceiverEnded(_ announcement: String) {
        let recover = machine.finish()
        stopRelay()
        session = nil
        generation += 1
        pollTask?.cancel()
        pollTask = nil
        pendingArticle = nil
        player?.setCastState(deviceName: nil)
        player?.restoreLocalPosition(recover)
        Announcer.announce(announcement)
    }

    /// The Cast session ended (user disconnected, device lost, app
    /// dismissed). Stops the relay and returns playback to this
    /// device at the last confirmed position, paused and ready.
    @MainActor
    static func handleSessionEnded(error: Error?) {
        let recover = machine.finish()
        let wasCasting = relay != nil || session != nil
        stopRelay()
        session = nil
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        pollTask?.cancel()
        pollTask = nil
        pendingArticle = nil
        player?.setCastState(deviceName: nil)
        if wasCasting {
            player?.restoreLocalPosition(recover)
            let prefix = error == nil ? "Casting ended." : "Casting connection lost."
            Announcer.announce("\(prefix) \(spokenTitle()) is paused on this device at \(AudioPlayer.formatTime(recover)). Press Play to continue here.")
        } else {
            Announcer.announce("Casting stopped.")
        }
    }

    /// Full teardown for an explicit local stop: machine, relay, and
    /// polls end; the session object is dropped. The receiver was
    /// already told to stop by `routeStop`.
    @MainActor
    private static func teardownSession() {
        loadTask?.cancel()
        loadTask = nil
        pollTask?.cancel()
        pollTask = nil
        _ = machine.finish()
        stopRelay()
        session = nil
        generation += 1
        pendingArticle = nil
        player?.setCastState(deviceName: nil)
    }

    @MainActor
    private static func stopRelay() {
        relay?.stop()
        relay = nil
    }

    @MainActor
    private static func spokenTitle() -> String {
        if let title = player?.currentTitle, !title.isEmpty { return title }
        return "The episode"
    }
}

/// Watches Cast sessions: a started session picks up the player's
/// current episode, a resumed session re-attaches when this device
/// still holds the episode, and an ended session stops the relay and
/// returns playback to this device at the last receiver position.
final class CastSessionListener: NSObject, GCKSessionManagerListener {
    static let shared = CastSessionListener()

    func sessionManager(_ sessionManager: GCKSessionManager, didStart session: GCKCastSession) {
        Task { @MainActor in CastService.castCurrentMedia(to: session) }
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didResumeCastSession session: GCKCastSession) {
        Task { @MainActor in
            if CastService.isCasting {
                Announcer.announce("Casting resumed on \(session.device.friendlyName ?? "Cast device").")
            } else if let player = CastService.player, player.currentArticle != nil {
                CastService.castCurrentMedia(to: session)
            } else {
                Announcer.announce("A Cast session is already running on \(session.device.friendlyName ?? "Cast device").")
            }
        }
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didEnd session: GCKCastSession,
                        withError error: Error?) {
        Task { @MainActor in CastService.handleSessionEnded(error: error) }
    }
}

/// Google's Cast button (device picker and session control), labeled
/// for VoiceOver; the framework's own dialog is accessible. While
/// casting, the value reports the connection and the hint says the
/// local controls now drive the receiver.
struct CastButtonView: UIViewRepresentable {
    func makeUIView(context: Context) -> GCKUICastButton {
        let button = GCKUICastButton(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        button.accessibilityLabel = "Google Cast"
        button.accessibilityHint = "Sends playback to a Chromecast or Google TV device."
        return button
    }

    func updateUIView(_ button: GCKUICastButton, context: Context) {
        if CastService.isCasting {
            button.accessibilityValue = "Connected"
            button.accessibilityHint = "Casting now. Play, pause, seek, and stop controls apply to the Cast device."
        } else {
            button.accessibilityValue = nil
            button.accessibilityHint = "Sends playback to a Chromecast or Google TV device."
        }
    }
}
