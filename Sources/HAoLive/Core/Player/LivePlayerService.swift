// LivePlayerService.swift
// HAo Live — playback facade over the single mpv engine.
// wzgrx/PureLive v4 (chen 2026-11-28 designated it the
// reference; verified in the local clone, HEAD c0932e8):
// mpv is THE ONLY engine ("the only engine in v4",
// packages/live_player/lib/src/mpv_engine.dart:38) — no
// MediaKit/FlvLzc/BetterPlayer, no kernel switch in settings
// (KernelTile shows mpv and cannot be changed). chen 19:03
// also decided: no system player, only mpv. Build 9/10's
// HLS→system-player-first split is deleted, and the AVPlayer
// fallback is gone with it — AVPlayerEngine.swift is deleted.
// Sweep, translated to Swift: attempt(source) fails -> next
// source on the same engine -> sources exhausted -> re-resolve
// once, sweep the fresh list -> nothing left -> fail honestly.
// "Fails" means the engine reported a hard error, or no picture
// appeared within the source-open timeout (18 s — Pure Live's
// SessionTimings.sourceOpen; build 36's header misread it as the
// 8 s slowAfter, which is UI-only: room_status.dart shows
// "加载较慢" at 8 s but switches nothing).
// Recovery never changes quality (wzgrx _refreshPlan always
// asks for the current quality): the sweep stays inside the
// quality in play, and retry rounds return to its first line.
// A presented-frame stall recreates the engine once (wzgrx
// recovery step 3): a fresh engine retries GL, and falls to
// the software renderer when GL cannot be built — so a dead
// GPU path never kills playback outright.
// Signed URLs have a lease: a Douyu FLV line carries
// `expire=300` — the CDN closes it 5 minutes after issuance —
// and a Huya web-template URL carries a 125 s transport lease
// (Pure Live's _transportInvalidAge), so the service refreshes
// the stream before the lease ends (Pure Live's
// getPlayUrlRefreshAt: 45 s before expiry, or a quarter of the
// lifetime for short leases), instead of letting the picture
// freeze mid-stream. Streams without a known expiry (patched ws
// lines, HLS) get no timer. A lease refresh re-resolves and
// switches on the SAME engine (Pure Live: switching quality/line
// does not rebuild the player) — only a missing match falls back
// to a full reopen. FLV lease renewals go through the session
// FLV splicer instead of a reopen — see FlvSplicer.swift
// (FlvSplicer + FlvRelay routing) and LoopbackRelay.swift (the
// 127.0.0.1 server mpv plays from); the refresh() below only
// runs for lines the splicer does not own.
// Before the next candidate, sources are re-resolved through
// sourceRefresh (Pure Live's onEngineFallbackSources: signed URLs
// are single-use, so a fresh resolve is needed per attempt).
//
// The service only reports .playing when an engine actually shows
// a picture. Tried streams are remembered for this open() only;
// a manual play / switch clears the memory first.

import Combine
import Foundation
import os
import UIKit

@MainActor
final class LivePlayerService: ObservableObject {
    enum State: Equatable {
        case idle
        case loading
        case playing
        case paused
        case failed(String)
    }

    /// Pure Live's source-open timeout (SessionTimings.sourceOpen):
    /// 18 s with no picture means the attempt failed — prompt to
    /// switch lines. The 8 s is slowAfter (room_status.dart): only
    /// a "加载较慢" notice, no switch.
    static let sourceOpenTimeout: TimeInterval = 18
    /// UI-only slow notice (wzgrx live_status.dart slowAfter).
    static let slowNoticeTimeout: TimeInterval = 8

    private let log = Logger(subsystem: "live.haostudio", category: "player")

    @Published private(set) var state: State = .idle
    @Published private(set) var currentStream: PlayStream?
    @Published private(set) var availableStreams: [PlayStream] = []
    @Published private(set) var engineName: String = "—"
    /// Visible notice while loading (e.g. the 8 s watchdog fired
    /// and the service switched lines). Cleared when a stream
    /// becomes ready. The room view shows this under the spinner.
    @Published private(set) var notice: String?

    /// Archive (replay) mode (build 25): the room's player is
    /// playing a recorded broadcast instead of the live stream.
    /// Position/duration are the VOD timeline in seconds, fed by
    /// the engine's time-pos/duration observation.
    @Published private(set) var isArchiveMode = false
    @Published private(set) var archivePosition: TimeInterval = 0
    @Published private(set) var archiveDuration: TimeInterval = 0
    @Published private(set) var archiveTitle: String = ""
    /// The live streams to return to when leaving archive mode,
    /// with the live quality/line preference at the time.
    private var liveStreams: [PlayStream] = []
    private var livePreferredQuality: String?
    private var livePreferredLine: String?

    /// The one container view the room embeds (inline and fullscreen
    /// share it — only one shows at a time). The active engine's
    /// video view is pinned inside it.
    let videoContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = .black
        return view
    }()

    /// Re-resolve the room's streams (fresh signed URLs). Set by the
    /// room view, which owns the site + room. Called once before the
    /// next engine in the sweep, and by refresh().
    var sourceRefresh: (() async -> [PlayStream])?

    private var engines: [any PlayerEngine] = []
    private var candidates: [PlayStream] = []
    private var triedStreamIDs: Set<String> = []
    /// Whether any stream has reached .playing since the last
    /// open()/play() (chen 2026-11-29: "拿到流畅的播放地址就一直
    /// 播呀"). Before anything plays, the sweep may fall through
    /// to any quality to find a working URL; once a stream plays,
    /// recovery stays inside its quality (Pure Live parity).
    private var hasPlayedThisOpen = false
    /// Whether the engine was already recreated once for a
    /// presented-frame stall in this open (wzgrx recovery step 3:
    /// recreate once, not in a loop). Reset on every open/play.
    private var engineRecreated = false
    /// The loopback relay (LoopbackRelay.swift), started lazily on
    /// the first relayed open and kept for the service's lifetime;
    /// closed in stop(). Serves the spliced FLV mpv plays from.
    private var relay: LoopbackRelay?
    /// The relay input currently owned by the playing stream, if
    /// the stream is relayed. While set, the splicer — not the
    /// lease timer — owns renewals (see engineDidBecomeReady).
    private var activeRelayInput: FlvRelayInput?
    /// The HLS relay input currently owned by the playing stream,
    /// if the line is relayed for segment restore (Bigo). While
    /// set, mpv plays from the loopback relay, not the upstream.
    private var activeHlsRelayInput: HlsRelayInput?
    private var activeEngine: (any PlayerEngine)?
    private var watchdogTask: Task<Void, Never>?
    /// Mid-playback stall watchdogs (wzgrx SessionTimings +
    /// _armMoveWatchdog/_armFrameWatchdog/_armBufferingWatchdog).
    /// The 8 s startup watchdog only covers loading; once playing,
    /// a CDN dip that drains the 6 s cache used to freeze the
    /// picture with no recovery at all. One 1 s poll task checks
    /// all three conditions; each fires its own recovery.
    static let stallNoticeInterval: TimeInterval = 4
    static let stallFailureInterval: TimeInterval = 12
    static let frameStallInterval: TimeInterval = 10
    static let recoveryBudgetResetInterval: TimeInterval = 30
    static let liveRetryDelays: [TimeInterval] = [0.75, 2]
    private var stallWatchdogTask: Task<Void, Never>?
    /// Last live time-pos seen and when it last moved. The move
    /// watchdog only judges by movement once the position has
    /// moved at least once (wzgrx _engineMoves): a live time-pos
    /// that never advances says nothing.
    private var lastPosition: TimeInterval?
    private var lastMoveAt: Date?
    private var positionMoved = false
    /// Last presented-frame signal from the engine (render update
    /// callback, throttled to ~1/s).
    private var lastFrameAt: Date?
    /// When the engine last reported paused-for-cache (nil while
    /// data flows). The buffering watchdog's signal.
    private var pausedForCacheSince: Date?
    /// Whether the current stall has already been noticed (shown
    /// as a recovery attempt); a noticed stall is not counted
    /// again when it errors (wzgrx _noticeStall/_stallNoticed).
    private var stallNoticed = false
    /// Recovery budget (wzgrx _recoveries/_refreshAttempts/
    /// _retryRounds, reset after 30 s of sustained playback):
    /// at most two refreshes per budget, two retry rounds
    /// (750 ms, 2 s), engine recreated once.
    private var recoveries = 0
    private var recoveryRefreshes = 0
    private var retryRounds = 0
    private var budgetTask: Task<Void, Never>?
    /// A recovery is running; its steps own the sweep until it
    /// succeeds or fails honestly. Any newer sweep action
    /// (manual switch, engine failure, new open) clears it and
    /// takes over.
    private var recovering = false
    /// Lease-refresh timer for the currently playing stream
    /// (PlayStream.expiresAt). Fires refresh() before the signed
    /// URL dies. Cancelled on every open/play/stop; (re)scheduled
    /// only when an engine actually becomes ready, so a failed
    /// candidate's lease never interrupts the stream that
    /// replaced it.
    private var leaseTask: Task<Void, Never>?
    private var lastErrorMessage: String?
    private var refreshedForEngine = false
    /// Whether the current open already re-resolved once after
    /// exhausting its candidates (wzgrx recovery step 1: at most
    /// two refreshes per budget; HAoLive allows one).
    private var generation = 0

    var isPlaying: Bool {
        state == .playing
    }

    /// Open a room's streams. Picks the best stream by preference,
    /// or reports failure when the platform offered no stream.
    func open(streams: [PlayStream], preferredQuality: String?, preferredLine: String?) {
        generation += 1
        cancelWatchdog()
        cancelLeaseRefresh()
        cancelStallWatchdogs()
        resetRecoveryState()
        closeRelayInput()
        destroyEngines()
        engines = []
        availableStreams = streams
        triedStreamIDs = []
        // Build 37 regression: open() never cleared currentStream,
        // so sweepQuality read the PREVIOUS room's quality on every
        // room switch — a room without that quality failed outright
        // ("暂无可播放的线路") with playable lines sitting there.
        currentStream = nil
        notice = nil
        isArchiveMode = false
        archivePosition = 0
        archiveDuration = 0
        archiveTitle = ""
        guard let best = StreamPicker.best(streams: streams, preferredQuality: preferredQuality, preferredLine: preferredLine) else {
            state = .failed("暂无可播放的线路")
            return
        }
        // mpv is the only engine (wzgrx v4; chen 19:03: no system
        // player, only mpv). If mpv cannot be created the sweep
        // finds nothing and fails honestly below.
        engines = makeEngines()
        engineRecreated = false
        refreshedForEngine = false
        lastErrorMessage = nil
        candidates = [best] + streams.filter { $0.id != best.id }
        state = .loading
        // HLS lines whose segments are masked upstream are
        // relayed so the segments are restored first (ref
        // live_media bigoRelayRecipe); FLV + lease lines go
        // through the splicer relay instead. Direct otherwise —
        // the sweep below.
        if startHlsRelayed(best) { return }
        if startRelayed(best) { return }
        tryNextCandidate()
    }

    /// Manual play: clears the failure memory first, tries this
    /// stream first, then the rest as fallback.
    func play(stream: PlayStream) {
        generation += 1
        cancelWatchdog()
        cancelLeaseRefresh()
        cancelStallWatchdogs()
        resetRecoveryState()
        closeRelayInput()
        destroyEngines()
        engines = []
        triedStreamIDs = []
        currentStream = nil
        notice = nil
        isArchiveMode = false
        archivePosition = 0
        archiveDuration = 0
        archiveTitle = ""
        engines = makeEngines()
        engineRecreated = false
        refreshedForEngine = false
        lastErrorMessage = nil
        candidates = [stream] + availableStreams.filter { $0.id != stream.id }
        state = .loading
        if startHlsRelayed(stream) { return }
        if startRelayed(stream) { return }
        tryNextCandidate()
    }

    // MARK: - Archive (replay) mode

    /// Play a recorded broadcast in the room's player (build 25).
    /// `streams` are the replay's renditions, best first; the sweep
    /// stays inside them, and the live streams are kept to return
    /// to. The live danmaku feed is the view's job to pause while
    /// a replay plays — a live chat does not belong on a recording.
    func openArchive(streams: [PlayStream], title: String) {
        guard !streams.isEmpty else {
            state = .failed("暂无可播放的回放")
            return
        }
        liveStreams = availableStreams
        livePreferredQuality = currentStream?.quality
        livePreferredLine = currentStream?.line
        open(streams: streams, preferredQuality: streams.first?.quality, preferredLine: nil)
        isArchiveMode = true
        archiveTitle = title
        archivePosition = 0
        archiveDuration = 0
    }

    /// Back to the live stream: re-resolve fresh live URLs (the
    /// saved ones may have expired) and reopen with the live
    /// quality/line preference. With no live streams at all (an
    /// offline room's replays), the player just stops.
    func leaveArchive() {
        isArchiveMode = false
        archivePosition = 0
        archiveDuration = 0
        archiveTitle = ""
        guard let refresh = sourceRefresh else {
            if !liveStreams.isEmpty {
                open(streams: liveStreams, preferredQuality: livePreferredQuality, preferredLine: livePreferredLine)
            } else {
                stop()
            }
            return
        }
        let generation = generation
        state = .loading
        Task {
            let fresh = await refresh()
            guard generation == self.generation else { return }
            self.open(streams: fresh, preferredQuality: self.livePreferredQuality, preferredLine: self.livePreferredLine)
        }
    }

    /// Seek in the archive timeline (VOD only).
    func seek(to seconds: TimeInterval) {
        guard isArchiveMode else { return }
        activeEngine?.seek(to: seconds)
        archivePosition = seconds
    }
    /// rebuild the player — the switch happens on the current
    /// engine. Same quality, different line: switch at once. A
    /// quality change re-resolves first (the signed URL for the
    /// new tier may be stale by now), then switches on the same
    /// engine. No active engine yet: fall back to play().
    /// Archive mode: the qualities are the replay's own list —
    /// no live re-resolve, switch on the same engine directly.
    func switchStream(_ stream: PlayStream) {
        guard stream != currentStream else { return }
        if isArchiveMode {
            switchInEngine(stream)
            return
        }
        if stream.quality == currentStream?.quality {
            switchInEngine(stream)
            return
        }
        guard let refresh = sourceRefresh else {
            switchInEngine(stream)
            return
        }
        let generation = generation
        state = .loading
        Task {
            let fresh = await refresh()
            guard generation == self.generation else { return }
            self.availableStreams = fresh
            if let match = fresh.first(where: { $0.quality == stream.quality && $0.line == stream.line })
                ?? fresh.first(where: { $0.quality == stream.quality }) {
                self.switchInEngine(match)
            } else {
                self.play(stream: stream)
            }
        }
    }

    /// Switch to a stream on the CURRENT engine without
    /// destroying it. The old picture stays until the new stream
    /// connects (the engine's open() is a loadfile/item replace).
    /// A relayed stream is closed first; a spliceable target goes
    /// through the relay again, so every FLV + lease line plays
    /// relayed no matter how it was reached.
    private func switchInEngine(_ stream: PlayStream) {
        guard let engine = activeEngine else {
            play(stream: stream)
            return
        }
        generation += 1
        cancelWatchdog()
        cancelLeaseRefresh()
        closeRelayInput()
        // A manual switch supersedes any recovery in flight, and
        // the new stream's clock starts here — stale activity
        // timestamps must not judge it.
        recovering = false
        stallNoticed = false
        positionMoved = false
        lastPosition = nil
        lastMoveAt = nil
        lastFrameAt = Date()
        pausedForCacheSince = nil
        triedStreamIDs = []
        notice = nil
        candidates = [stream] + availableStreams.filter { $0.id != stream.id }
        if startHlsRelayed(stream, engine: engine) { return }
        if startRelayed(stream, engine: engine) { return }
        attempt(engine: engine, stream: stream)
    }

    /// Re-resolve sources and switch on the SAME engine, keeping
    /// the current quality / line (Pure Live's lease refresh).
    /// Only when no fresh stream matches the current quality /
    /// line does it fall back to a full reopen.
    func refresh() {
        guard let refresh = sourceRefresh else { return }
        let generation = generation
        Task {
            let fresh = await refresh()
            guard generation == self.generation else { return }
            self.availableStreams = fresh
            if let current = self.currentStream,
               let match = fresh.first(where: { $0.quality == current.quality && $0.line == current.line })
                ?? fresh.first(where: { $0.quality == current.quality }) {
                self.switchInEngine(match)
            } else {
                self.open(
                    streams: fresh,
                    preferredQuality: self.currentStream?.quality,
                    preferredLine: self.currentStream?.line
                )
            }
        }
    }

    func pause() {
        activeEngine?.pause()
        if state == .playing { state = .paused }
        // No movement is expected while paused; the stall poll
        // stops until resume re-arms it.
        cancelStallWatchdogs()
    }

    func resume() {
        activeEngine?.play()
        if state == .paused {
            state = .playing
            // The pause gap is not a stall: the clock restarts here.
            lastMoveAt = Date()
            lastFrameAt = Date()
            pausedForCacheSince = nil
            armStallWatchdogs()
            armBudgetReset()
        }
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    /// Video fit for the active engine (Pure Live's video-fit button).
    func setVideoFit(fill: Bool) {
        activeEngine?.setVideoFit(fill: fill)
    }

    func stop() {
        generation += 1
        cancelWatchdog()
        cancelLeaseRefresh()
        cancelStallWatchdogs()
        resetRecoveryState()
        // Cut the upstream first, then stop the engine: the engine
        // must not read a half-closed relay as a playback failure.
        closeRelayInput()
        activeEngine?.stop()
        destroyEngines()
        relay?.close()
        relay = nil
        activeEngine = nil
        engines = []
        candidates = []
        currentStream = nil
        availableStreams = []
        triedStreamIDs = []
        lastErrorMessage = nil
        notice = nil
        engineName = "—"
        isArchiveMode = false
        archivePosition = 0
        archiveDuration = 0
        archiveTitle = ""
        state = .idle
    }

    // MARK: - FLV relay (wzgrx flvSplice)

    /// Stops serving the active relay input, if any. The path 404s
    /// immediately and the splicer ends. Idempotent.
    private func closeRelayInput() {
        activeRelayInput?.close()
        activeRelayInput = nil
        activeHlsRelayInput?.close()
        activeHlsRelayInput = nil
    }

    /// Why a relay renewal could not resolve a fresh line. The
    /// splicer only ever logs the description (see SpliceEvent
    /// .renewFailed), so this stays a plain Sendable error.
    enum RelayRenewError: Error, Sendable {
        case noRefresher
        case noMatchingLine
    }

    /// Plays an FLV + lease line through the loopback relay when
    /// the line is spliceable (FlvRelay.shouldSplice) and a
    /// refresher exists; returns false when the line must play
    /// direct instead (not spliceable, no refresher, no engine, or
    /// the relay could not start — the caller then falls through
    /// to the direct sweep). mpv opens the relay URL once and
    /// never reopens: renewals are spliced in upstream.
    @discardableResult
    private func startRelayed(_ stream: PlayStream, engine: (any PlayerEngine)? = nil) -> Bool {
        guard FlvRelay.shouldSplice(stream: stream, canRenew: sourceRefresh != nil) else { return false }
        guard let engine = engine ?? engines.first else {
            log.error("relay: no engine to play the relayed line")
            return false
        }
        if relay == nil {
            do {
                relay = try LoopbackRelay.start()
            } catch {
                log.error("relay: loopback server failed to start: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }
        guard let relay else { return false }
        let generation = generation
        let input = relay.openFlv(
            line: stream,
            renew: { [weak self] current in
                guard let self else { throw RelayRenewError.noRefresher }
                // Hop to the main actor: sourceRefresh is a
                // non-Sendable closure the service owns, and the
                // splicer calls this from its own task.
                return try await self.renewLine(current)
            },
            onEvent: { [weak self] event in
                Task { @MainActor in self?.handleSpliceEvent(event, generation: generation) }
            },
            onRenewed: { [weak self] line in
                Task { @MainActor in self?.currentStream = line }
            }
        )
        activeRelayInput = input
        candidates = [stream]
        state = .loading
        attempt(engine: engine, stream: stream, overrideURL: input.uri)
        return true
    }

    /// Plays an HLS line whose segments are masked upstream
    /// through the loopback relay (ref live_media
    /// bigoRelayRecipe / BigoHlsProtection): the relay rewrites
    /// the playlists to point back here and un-masks each
    /// protected segment before mpv sees it. Returns false when
    /// the line needs no restore, or no engine / relay is
    /// available — the caller then falls through to the FLV
    /// relay or the direct sweep.
    @discardableResult
    private func startHlsRelayed(_ stream: PlayStream, engine: (any PlayerEngine)? = nil) -> Bool {
        guard stream.needsHlsSegmentRestore else { return false }
        guard let engine = engine ?? engines.first else {
            log.error("relay: no engine to play the relayed line")
            return false
        }
        if relay == nil {
            do {
                relay = try LoopbackRelay.start()
            } catch {
                log.error("relay: loopback server failed to start: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }
        guard let relay else { return false }
        let input = relay.openHls(line: stream) { playlist in
            guard let seed = try BigoHlsProtection.seed(fromManifest: playlist) else { return nil }
            return { segment in try BigoHlsProtection.transformSegment(segment, seed: seed) }
        }
        activeHlsRelayInput = input
        candidates = [stream]
        state = .loading
        attempt(engine: engine, stream: stream, overrideURL: input.uri)
        return true
    }

    /// Re-resolves and picks the fresh line for the same quality
    /// + line (wzgrx selectRelayRenewal: same CDN, then same
    /// quality). Runs on the main actor; the splicer's @Sendable
    /// renew closure calls it through an await hop.
    private func renewLine(_ current: PlayStream) async throws -> PlayStream {
        guard let refresh = sourceRefresh else { throw RelayRenewError.noRefresher }
        let fresh = await refresh()
        guard let match = fresh.first(where: { $0.quality == current.quality && $0.line == current.line })
            ?? fresh.first(where: { $0.quality == current.quality }) else {
            throw RelayRenewError.noMatchingLine
        }
        return match
    }

    /// Handles splicer events on the main actor. Renewals and
    /// switches need no service action — the old picture keeps
    /// playing until the new connection's first keyframe, and the
    /// splicer retries a failed renewal itself after 10 s. When
    /// the relay ends, the engine's EOF failure drives the sweep
    /// (MpvPlayerEngine reports end-file as a failure); the
    /// 3-second guard below only fires if that failure never
    /// arrives and the player is stuck on a dead stream.
    private func handleSpliceEvent(_ event: SpliceEvent, generation: Int) {
        guard generation == self.generation else { return }
        switch event {
        case .renewing:
            log.info("relay: renewing")
        case let .switched(line, _, shifted, oldEnded, _):
            log.info("relay: switched to \(line.id, privacy: .public) shifted=\(shifted) oldEnded=\(oldEnded)")
        case let .renewFailed(reason):
            log.info("relay: renew failed (\(reason, privacy: .public)); old stream continues")
        case let .ended(reason):
            log.info("relay: ended (\(reason, privacy: .public))")
            let deadStream = currentStream
            activeRelayInput = nil
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard generation == self.generation,
                      self.currentStream?.id == deadStream?.id,
                      self.state == .playing else { return }
                self.lastErrorMessage = "直播流已结束"
                self.tryNextCandidate()
            }
        }
    }

    // MARK: - Sweep

    /// The engine for one open: mpv, and only mpv (wzgrx v4's
    /// "the only engine"; chen 19:03: no system player). An empty
    /// list means mpv could not be created — the sweep then fails
    /// honestly instead of playing through a wrong engine.
    private func makeEngines() -> [any PlayerEngine] {
        #if canImport(Libmpv)
        let mpv = MpvPlayerEngine()
        if mpv.isAvailable { return [mpv] }
        #endif
        return []
    }

    private func destroyEngines() {
        #if canImport(Libmpv)
        for engine in engines {
            (engine as? MpvPlayerEngine)?.destroy()
        }
        #endif
    }

    /// Next candidate on the single mpv engine. When the engine
    /// exhausts its candidates, sources are re-resolved once, then
    /// the fresh list is swept; nothing left means fail honestly.
    /// A presented-frame stall (GL black) recreates the engine
    /// once instead of sweeping on (wzgrx recovery step 3) — see
    /// engine(_:didFailWith:).
    /// The quality the sweep stays inside (wzgrx _refreshPlan
    /// always asks for the current quality — recovery never
    /// changes quality). The current stream's quality once an
    /// attempt is in flight; before the first attempt, the first
    /// candidate's (the picked stream's) quality.
    private var sweepQuality: String? {
        currentStream?.quality ?? candidates.first?.quality
    }

    private func tryNextCandidate() {
        cancelWatchdog()
        guard let engine = engines.first else {
            state = .failed("播放器未能初始化")
            return
        }
        // Same quality first (see sweepQuality): once a stream
        // plays, a stall must not step the picture down a tier.
        // Before anything plays, though, fall through to any
        // untried line — a room must not fail while a playable
        // line exists in another tier (chen 2026-11-29: get a
        // smooth URL and keep playing it). This is a deliberate,
        // user-directed deviation from Pure Live, whose session
        // fails the room when the one chosen quality is dead:
        // the open phase finds ANY working URL, the recovery
        // phase then stays in its quality.
        let sameQuality = candidates.first(where: {
            $0.quality == sweepQuality && !triedStreamIDs.contains($0.id) && engine.canPlay($0)
        })
        let candidate = sameQuality ?? (!hasPlayedThisOpen ? candidates.first(where: {
            !triedStreamIDs.contains($0.id) && engine.canPlay($0)
        }) : nil)
        if let candidate {
            // A re-resolved Bigo line must go through the HLS
            // relay again, not direct — its segments are still
            // masked upstream.
            if startHlsRelayed(candidate, engine: engine) { return }
            attempt(engine: engine, stream: candidate)
            return
        }
        if !refreshedForEngine, let refresh = sourceRefresh {
            refreshedForEngine = true
            let generation = generation
            Task {
                let fresh = await refresh()
                guard generation == self.generation else { return }
                self.availableStreams = fresh
                self.candidates = fresh
                self.tryNextCandidate()
            }
            return
        }
        state = .failed(lastErrorMessage ?? "暂无可播放的线路")
    }

    /// Tries one stream on one engine. `overrideURL` is the
    /// loopback relay URL for a spliced line: mpv opens it with
    /// no upstream headers (the relay carries them upstream
    /// itself). A direct attempt clears the relay input first —
    /// a direct stream is never relay-owned.
    private func attempt(engine: any PlayerEngine, stream: PlayStream, overrideURL: URL? = nil) {
        triedStreamIDs.insert(stream.id)
        currentStream = stream
        engineName = displayName(for: engine)
        log.info("尝试 \(self.engineName, privacy: .public) 播 \(stream.quality, privacy: .public)/\(stream.line, privacy: .public)")
        state = .loading
        // Fresh clock baseline for the position reconcile (see
        // didUpdatePosition): the first position observation
        // after this sets the baseline; the first move after it
        // means the stream is really playing (wzgrx _awaitingMove).
        positionMoved = false
        lastPosition = nil
        activeEngine = engine
        engine.delegate = self
        attachVideoView(engine.videoView)
        if overrideURL == nil {
            activeRelayInput = nil
            // A direct attempt owns no HLS relay input either —
            // closing it drops its loopback route, so a later
            // open cannot serve a stale playlist.
            activeHlsRelayInput?.close()
            activeHlsRelayInput = nil
        }
        engine.open(url: overrideURL ?? stream.httpsURL, headers: overrideURL == nil ? stream.headers : [:], format: stream.format)
        startWatchdog(for: engine)
    }

    /// Engine display name with the mpv render path attached, so a
    /// device report can finally say GL or SW (build 11): the
    /// render path used to be invisible everywhere.
    private func displayName(for engine: any PlayerEngine) -> String {
        #if canImport(Libmpv)
        if let mpv = engine as? MpvPlayerEngine {
            let base: String
            switch mpv.renderPath {
            case .gl: base = "mpv (GL)"
            case .sw: base = "mpv (SW)"
            case .glFailed(let reason): base = "mpv (SW：GL失败：\(reason))"
            }
            // The decoder actually in use (hwdec-current): "no" =
            // software decode. Empty until the first property event
            // arrives — engineDidBecomeReady refreshes the name then.
            // Build 17: the hwdec mode the setting asked for, so a
            // "软解" reading says which side is at fault — mode
            // 关闭 means the setting turned hardware off; mode
            // 自动安全 with a 软解 current means mpv fell back.
            let decode = mpv.hwdecCurrent
            let modeText: String
            switch MpvPlayerEngine.hwdecMode {
            case "no": modeText = "关闭"
            case "auto": modeText = "自动"
            default: modeText = "自动安全"
            }
            let decoded: String
            if decode.isEmpty {
                decoded = "\(base) · \(modeText)"
            } else if decode == "no" {
                decoded = "\(base) · 软解 · \(modeText)"
            } else {
                decoded = "\(base) · \(decode) · \(modeText)"
            }
            // Build 15: Pure Live's stall diagnostics on the tag —
            // download speed (cache-speed) and dropped frames
            // (frame-drop-count, else decoder-frame-drop-count).
            // A 30M line needs 3.75 MB/s sustained; below that the
            // feed is starving. Drops climbing with a full cache
            // point at render/decode instead. The stalled case
            // stays bare so the pill reads "等缓冲" at a glance.
            if mpv.pausedForCache {
                return "等缓冲 · \(decoded)"
            }
            var tail = ""
            let seconds = Int(mpv.cacheDuration)
            if seconds > 0 { tail += " · 缓\(seconds)s" }
            let mbps = mpv.downloadBytesPerSecond / 1_000_000
            if mbps > 0 { tail += String(format: " · ↓%.1fMB/s", mbps) }
            let dropped = mpv.rendererDroppedFrames >= 0
                ? mpv.rendererDroppedFrames
                : mpv.decoderDroppedFrames
            if dropped > 0 { tail += " · 丢帧\(dropped)" }
            return decoded + tail
        }
        #endif
        return engine.name
    }

    private func attachVideoView(_ view: UIView) {
        videoContainerView.subviews.forEach { $0.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = false
        videoContainerView.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: videoContainerView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: videoContainerView.trailingAnchor),
            view.topAnchor.constraint(equalTo: videoContainerView.topAnchor),
            view.bottomAnchor.constraint(equalTo: videoContainerView.bottomAnchor),
        ])
    }

    // MARK: - Watchdog

    private func startWatchdog(for engine: any PlayerEngine) {
        cancelWatchdog()
        let generation = generation
        watchdogTask = Task {
            // 8 s: slow notice only (wzgrx slowAfter) — no switch.
            try? await Task.sleep(for: .seconds(Self.slowNoticeTimeout))
            guard generation == self.generation,
                  !Task.isCancelled,
                  self.state == .loading,
                  self.activeEngine === engine else { return }
            self.notice = "加载较慢"
            // 18 s: the source-open timeout (wzgrx sourceOpen) —
            // the attempt failed, switch lines.
            try? await Task.sleep(for: .seconds(Self.sourceOpenTimeout - Self.slowNoticeTimeout))
            guard generation == self.generation,
                  !Task.isCancelled,
                  self.state == .loading,
                  self.activeEngine === engine else { return }
            self.lastErrorMessage = "18 秒无画面，已切换线路"
            self.notice = "18 秒无画面，已切换线路"
            self.tryNextCandidate()
        }
    }

    private func cancelWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = nil
    }

    // MARK: - Mid-playback stall watchdogs + recovery

    /// Fresh open: the recovery budget starts over (wzgrx: the
    /// user's reopenings reset _recoveries/_refreshAttempts/
    /// _retryRounds).
    private func resetRecoveryState() {
        recoveries = 0
        recoveryRefreshes = 0
        retryRounds = 0
        stallNoticed = false
        recovering = false
        positionMoved = false
        lastPosition = nil
        lastMoveAt = nil
        lastFrameAt = nil
        pausedForCacheSince = nil
        hasPlayedThisOpen = false
    }

    /// Arms the 1 s poll that judges the playing stream three ways
    /// (wzgrx _armMoveWatchdog/_armFrameWatchdog/
    /// _armBufferingWatchdog): position still, no frame presented,
    /// paused-for-cache. Live only — archive mode is VOD, whose
    /// pauses and seeks are the user's, not stalls.
    private func armStallWatchdogs() {
        cancelStallWatchdogs()
        guard !isArchiveMode else { return }
        let generation = generation
        stallWatchdogTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard generation == self.generation, !Task.isCancelled else { return }
                if self.checkStall() { return }
            }
        }
    }

    /// One poll tick. Returns true when a stall fired a recovery
    /// (the loop ends; the recovery owns the sweep from here).
    private func checkStall() -> Bool {
        guard !recovering, state == .playing, !isArchiveMode else { return false }
        let now = Date()
        // Move: the stream clock stands still. 4 s shows the
        // recovery attempt; 12 s errors into the recovery chain.
        if positionMoved, let movedAt = lastMoveAt {
            let still = now.timeIntervalSince(movedAt)
            if still >= Self.stallFailureInterval {
                recoverFromStall(code: "playback_stall_timeout", message: "直播流停滞，正在重连")
                return true
            }
            if still >= Self.stallNoticeInterval, !stallNoticed {
                noticeStall()
            }
        }
        // Frame: no frame presented for 10 s. Skipped while the app
        // is backgrounded (no drawable — wzgrx _presentationVisible).
        if UIApplication.shared.applicationState == .active,
           let framedAt = lastFrameAt,
           now.timeIntervalSince(framedAt) >= Self.frameStallInterval {
            recoverFromStall(code: "video_frame_stall_timeout", message: "画面停滞，正在重连")
            return true
        }
        // Buffering: paused-for-cache for 12 s.
        if let since = pausedForCacheSince,
           now.timeIntervalSince(since) >= Self.stallFailureInterval {
            recoverFromStall(code: "buffering_stall_timeout", message: "缓冲超时，正在重连")
            return true
        }
        return false
    }

    /// The source stands still: the first attempt of the recovery
    /// shows now (wzgrx _noticeStall — _recover does not count it
    /// again).
    private func noticeStall() {
        stallNoticed = true
        recoveries += 1
        notice = "正在重连（第 \(recoveries) 次）"
        log.info("卡顿：位置 4 秒未动，显示重连第 \(self.recoveries) 次")
    }

    private func cancelStallWatchdogs() {
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil
        budgetTask?.cancel()
        budgetTask = nil
    }

    /// Sustained playback restores the refresh, retry and
    /// recreation budgets (wzgrx _armBudgetReset).
    private func armBudgetReset() {
        budgetTask?.cancel()
        let generation = generation
        budgetTask = Task {
            try? await Task.sleep(for: .seconds(Self.recoveryBudgetResetInterval))
            guard generation == self.generation, !Task.isCancelled,
                  self.state == .playing, !self.recovering else { return }
            self.recoveryRefreshes = 0
            self.retryRounds = 0
            self.recoveries = 0
            self.engineRecreated = false
        }
    }

    /// A watchdog fired: show the recovery attempt and run the
    /// chain (wzgrx _recover): re-resolve fresh URLs (at most
    /// two per budget) → next line → recreate the engine once →
    /// two retry rounds (750 ms, 2 s) → fail honestly.
    private func recoverFromStall(code: String, message: String) {
        guard !recovering, state == .playing, !isArchiveMode else { return }
        recovering = true
        cancelStallWatchdogs()
        if !stallNoticed { recoveries += 1 }
        stallNoticed = false
        notice = "正在重连（第 \(recoveries) 次）"
        lastErrorMessage = message
        state = .loading
        log.info("卡顿恢复（\(code)）：第 \(self.recoveries) 次")
        let generation = generation
        Task {
            await self.runRecovery(generation: generation)
        }
    }

    private func runRecovery(generation: Int) async {
        // Each round gets fresh refresh + line budgets (wzgrx
        // _scheduleRetryRound); the round count itself only resets
        // after sustained playback.
        var round = 0
        while generation == self.generation, recovering, state == .loading {
            // 1. Re-resolve fresh URLs, same engine, same line.
            if recoveryRefreshes < 2, let fresh = await refreshOnce() {
                guard generation == self.generation, recovering else { return }
                availableStreams = fresh
                candidates = fresh
                if let current = currentStream,
                   let match = fresh.first(where: { $0.quality == current.quality && $0.line == current.line })
                       ?? fresh.first(where: { $0.quality == current.quality }) {
                    switchInEngine(match)
                    recovering = false
                    return
                }
                // Re-resolved but no matching line: the fresh list
                // is still the candidate pool for the next step.
            }
            // 2. Next untried line.
            if let next = nextUntriedLine() {
                let failedID = currentStream?.id
                switchInEngine(next)
                if let failedID { triedStreamIDs.insert(failedID) }
                recovering = false
                return
            }
            // 3. Recreate the engine once for a stall (wzgrx
            // recovery step 3; the fresh engine retries GL and
            // falls to the software renderer when GL cannot be
            // built).
            if !engineRecreated, let stream = currentStream {
                recreateEngineOnce(for: stream)
                recovering = false
                return
            }
            // 4. Retry rounds: 750 ms, then 2 s. A new round gets
            // fresh refresh + line budgets.
            guard round < Self.liveRetryDelays.count else { break }
            let delay = Self.liveRetryDelays[round]
            round += 1
            retryRounds = round
            recoveryRefreshes = 0
            triedStreamIDs = []
            log.info("卡顿恢复：第 \(round) 轮重试，\(delay) 秒后")
            try? await Task.sleep(for: .seconds(delay))
            guard generation == self.generation, recovering, !Task.isCancelled else { return }
        }
        // Nothing recovered it: fail honestly, with the room's
        // retry button. A user action that already took over
        // (pause, manual switch, new open) exits quietly instead.
        guard generation == self.generation, state == .loading else {
            recovering = false
            return
        }
        recovering = false
        state = .failed(lastErrorMessage ?? "直播流已中断，请重试")
    }

    /// Re-resolve the room's streams once, with Pure Live's 12 s
    /// source-refresh timeout (wzgrx SessionTimings.sourceRefresh).
    /// Returns nil when there is no refresher, it times out, or it
    /// returns nothing. Does not switch anything — the caller
    /// decides what to play.
    private func refreshOnce() async -> [PlayStream]? {
        guard sourceRefresh != nil else { return nil }
        recoveryRefreshes += 1
        let fresh: [PlayStream]? = await withThrowingTaskGroup(of: [PlayStream]?.self) { group in
            // The task-group child captures only self (MainActor-isolated,
            // allowed in a @Sendable closure) and hops back to the
            // MainActor to run the refresher. Capturing the `sourceRefresh`
            // closure itself is a compile error on Xcode 26.2 — it is a
            // non-Sendable local, and passing it as a 'sending' parameter
            // risks data races (primary #80, one error at 982:19 repeated
            // 20 times, once per file in the batch compile).
            group.addTask { await self.runSourceRefresh() }
            group.addTask {
                try? await Task.sleep(for: .seconds(12))
                return nil
            }
            guard let first = try? await group.next() else { return nil }
            group.cancelAll()
            return first
        }
        guard let fresh, !fresh.isEmpty else { return nil }
        return fresh
    }

    /// Runs the room view's refresher, always on the MainActor. Split
    /// out of refreshOnce() so the task-group child never receives the
    /// non-Sendable closure value itself (see above).
    private func runSourceRefresh() async -> [PlayStream]? {
        guard let refresh = sourceRefresh else { return nil }
        return await refresh()
    }

    /// The next line the sweep has not tried yet, if any — the
    /// recovery's "next line" step (wzgrx _recover: mark the
    /// failed line, open the next).
    private func nextUntriedLine() -> PlayStream? {
        guard let engine = activeEngine else { return nil }
        // Same quality only (see sweepQuality): a stall must not
        // step the picture down a tier.
        return candidates.first {
            $0.quality == sweepQuality && $0.id != currentStream?.id
                && !triedStreamIDs.contains($0.id) && engine.canPlay($0)
        }
    }

    /// Recreate the engine once for a stall (wzgrx recovery step 3):
    /// the fresh engine retries GL and falls to the software
    /// renderer when GL cannot be built; the current stream is
    /// retried on it. Only once per budget — a second stall sweeps
    /// on to the next line instead.
    private func recreateEngineOnce(for stream: PlayStream) {
        engineRecreated = true
        log.info("重建播放器一次")
        destroyEngines()
        engines = makeEngines()
        activeEngine = nil
        triedStreamIDs.remove(stream.id)
        candidates = [stream] + availableStreams.filter { $0.id != stream.id }
        state = .loading
        tryNextCandidate()
    }

    // MARK: - Lease refresh

    /// Arm the refresh for the playing stream's lease. The instant
    /// is FlvRelay.refreshAt (the platform's own lead — Douyin
    /// 10 min — or 45 s before expiry, or a quarter of the
    /// lifetime for short leases). A stream with no expiry gets
    /// no timer; an already-due lease refreshes at once (the
    /// fresh URL carries a fresh lease).
    ///
    /// A lease that cuts the connection (Douyu, Huya) reopens the
    /// engine with fresh URLs (refresh()); a lease that does not
    /// cut (Douyin — wzgrx _schedulePrefetch) only fetches fresh
    /// credentials in the background for the next reconnect — the
    /// healthy transport is never touched.
    private func scheduleLeaseRefresh(for stream: PlayStream) {
        cancelLeaseRefresh()
        guard let refreshAt = FlvRelay.refreshAt(for: stream) else { return }
        let delay = refreshAt.timeIntervalSinceNow
        let generation = generation
        let cuts = stream.cutsConnection
        leaseTask = Task {
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard generation == self.generation, !Task.isCancelled else { return }
            if cuts {
                self.refresh()
            } else if let refresh = self.sourceRefresh {
                let fresh = await refresh()
                guard generation == self.generation else { return }
                self.availableStreams = fresh
            }
        }
    }

    private func cancelLeaseRefresh() {
        leaseTask?.cancel()
        leaseTask = nil
    }
}

// MARK: - PlayerEngineDelegate

extension LivePlayerService: PlayerEngineDelegate {
    func engineDidBecomeReady(_ engine: any PlayerEngine) {
        guard engine === activeEngine, state == .loading else { return }
        cancelWatchdog()
        notice = nil
        state = .playing
        hasPlayedThisOpen = true
        // Refresh the display name now: hwdec-current has arrived by
        // the first frame, so the on-screen render-path pill gains
        // the decoder (GL + 软解 is the 原画 lag signature).
        engineName = displayName(for: engine)
        log.info("就绪：\(self.engineName, privacy: .public)")
        engine.play()
        // Relayed lines are owned by the splicer: their renewal
        // instant is FlvRelay.refreshAt, not the lease timer.
        // Arming the timer here as well would double-refresh.
        if let stream = currentStream, activeRelayInput == nil {
            scheduleLeaseRefresh(for: stream)
        }
        // Mid-playback watchdogs start now, with fresh activity
        // timestamps; the recovery itself is over (a recovery that
        // landed here succeeded). The budget counters are NOT
        // reset here — only 30 s of sustained playback does that.
        recovering = false
        stallNoticed = false
        positionMoved = false
        lastPosition = nil
        lastMoveAt = nil
        lastFrameAt = Date()
        pausedForCacheSince = nil
        armStallWatchdogs()
        armBudgetReset()
    }

    func engine(_ engine: any PlayerEngine, didFailWith message: String) {
        // Loading OR playing: a mid-stream failure (e.g. the GL
        // path going black on a resolution change) must fail over
        // too, not freeze on a dead engine. The engine identity
        // check still ignores stale failures from old engines.
        guard engine === activeEngine, state == .loading || state == .playing else { return }
        lastErrorMessage = message
        notice = message
        // A replay ending is normal, not a failure: the recording
        // finished — park at the end, paused, instead of failing
        // over to the next rendition and then failing the room.
        if isArchiveMode, message == "直播流已结束" {
            cancelWatchdog()
            notice = nil
            archivePosition = archiveDuration
            state = .paused
            return
        }
        // wzgrx recovery step 3: a presented-frame stall (GL black)
        // recreates the engine once. The fresh engine retries GL
        // and falls to the software renderer when GL cannot be
        // built; the current stream is retried on it. Only once
        // per budget — a second stall sweeps on to the next line.
        // A recovery in flight stands down: this sweep owns the
        // room from here.
        recovering = false
        #if canImport(Libmpv)
        if let mpv = engine as? MpvPlayerEngine, mpv.glStalled, !engineRecreated,
           let stream = currentStream {
            recreateEngineOnce(for: stream)
            return
        }
        #endif
        tryNextCandidate()
    }

    func engineDidRenderFirstFrame(_ engine: any PlayerEngine) {
        // mpv reports ready on the first frame itself; the watchdog
        // is cancelled there. Nothing extra to do here.
    }

    func engineDidPresentFrame(_ engine: any PlayerEngine) {
        // Frame watchdog's signal (wzgrx _armFrameWatchdog): the
        // engine asks for a render whenever a new frame is ready.
        guard engine === activeEngine else { return }
        lastFrameAt = Date()
        // No frame reconcile here: Pure Live on iOS has none
        // (reportsFrames is Windows-only; session _reconcile runs
        // on position movement). Build 36 reconciled on 2
        // presented frames — removed in build 37; the position
        // reconcile in didUpdatePosition is the safety net under
        // the GL first-frame ready signal. The frame watchdog
        // itself stays: it is the only guard for a GL renderer
        // gone black while mpv still decodes (position moves, no
        // frames) — a failure mode media_kit's texture path does
        // not have.
    }

    func engineCacheStateDidChange(_ engine: any PlayerEngine) {
        // Live tag refresh (build 14): only the active engine's
        // buffer state shows; stale engines never rewrite the pill.
        guard engine === activeEngine else { return }
        engineName = displayName(for: engine)
        // Buffering watchdog's signal (wzgrx _armBufferingWatchdog):
        // paused-for-cache going true starts the 12 s clock; data
        // flowing again clears it.
        #if canImport(Libmpv)
        if let mpv = engine as? MpvPlayerEngine {
            if mpv.pausedForCache {
                if pausedForCacheSince == nil { pausedForCacheSince = Date() }
            } else {
                pausedForCacheSince = nil
            }
        }
        #endif
    }

    func engine(_ engine: any PlayerEngine, didUpdatePosition position: TimeInterval, duration: TimeInterval) {
        guard engine === activeEngine else { return }
        if isArchiveMode {
            archivePosition = position
            if duration > 0 { archiveDuration = duration }
            return
        }
        // Live: the move watchdog's signal. time-pos is not a
        // timeline for live, but it advances while the stream
        // plays; a clock that stops moving is a stalled stream.
        if let last = lastPosition {
            if position != last {
                positionMoved = true
                lastMoveAt = Date()
            }
        } else {
            lastMoveAt = Date()
        }
        lastPosition = position
        // Pure Live's iOS reconcile (session _reconcile, position
        // only — iOS reports no frames): the stream's clock moving
        // while loading means it is really playing. This is the
        // safety net under the GL first-frame ready signal: if
        // that signal is ever lost, movement still clears loading
        // instead of spinning forever on a playing picture.
        if state == .loading && positionMoved {
            engineDidBecomeReady(engine)
        }
    }
}
