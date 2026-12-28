import AVFoundation
import Foundation

/// HTTP status from the item's most recent error log entry, when present.
func playerItemHTTPStatus(_ item: AVPlayerItem?) -> Int? {
    guard let events = item?.errorLog()?.events else { return nil }
    for event in events.reversed() where event.errorStatusCode > 0 {
        return event.errorStatusCode
    }
    return nil
}

extension VideoPlayerView {
    func addObservers(to item: AVPlayerItem) {
        // Called once per load: drop the previous item's registrations first
        // so removal at teardown stays balanced (KVO throws on removing a
        // never-registered observer, and double-adds deliver twice).
        removeItemObservers()

        adBreakRanges = []
        lastAdBreakKey = nil
        let collector = AVPlayerItemMetadataCollector()
        collector.setDelegate(self, queue: .main)
        item.add(collector)
        metadataCollector = collector
        updateAdBreakState()

        item.addObserver(self, forKeyPath: "status", options: [.new, .old], context: nil)
        item.addObserver(self, forKeyPath: "playbackBufferEmpty", options: [.new], context: nil)
        item.addObserver(self, forKeyPath: "playbackLikelyToKeepUp", options: [.new], context: nil)
        item.addObserver(self, forKeyPath: "playbackBufferFull", options: [.new], context: nil)
        // Report the video's display size so the Dart subtitle overlay can pin
        // captions to the video's content rect (platform views don't emit this
        // the way the texture renderer does).
        item.addObserver(self, forKeyPath: "presentationSize", options: [.new, .initial], context: nil)
        // Subtitle selection can change without a setSubtitleTrack call
        // (AVKit attach-time selection, native fullscreen CC menu); mirror it
        // to Dart so the app's picker never disagrees with what is rendered.
        item.addObserver(self, forKeyPath: "currentMediaSelection", options: [.new], context: nil)
        observedItem = item

        // Player-level observers are registered once per view, not per load
        if !hasPlayerStateObservers, let player = player {
            // Observe player's timeControlStatus to track play/pause state changes
            player.addObserver(self, forKeyPath: "timeControlStatus", options: [.new, .old], context: nil)

            // Observe AirPlay connection status
            player.addObserver(self, forKeyPath: "externalPlaybackActive", options: [.new, .initial], context: nil)
            hasPlayerStateObservers = true
        }

        // Observe audio route changes to detect AirPlay device changes
        // (remove first so re-loads don't stack duplicate deliveries)
        NotificationCenter.default.removeObserver(
            self,
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(playerItemFailedToPlay),
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: item
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(playerItemDidStall),
            name: AVPlayerItem.playbackStalledNotification,
            object: item
        )
    }

    /// Removes the KVO registrations made on [observedItem], if any.
    func removeItemObservers() {
        guard let item = observedItem else { return }
        if let collector = metadataCollector {
            item.remove(collector)
            metadataCollector = nil
        }
        item.removeObserver(self, forKeyPath: "status")
        item.removeObserver(self, forKeyPath: "playbackBufferEmpty")
        item.removeObserver(self, forKeyPath: "playbackLikelyToKeepUp")
        item.removeObserver(self, forKeyPath: "playbackBufferFull")
        item.removeObserver(self, forKeyPath: "presentationSize")
        item.removeObserver(self, forKeyPath: "currentMediaSelection")
        NotificationCenter.default.removeObserver(
            self,
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: item
        )
        NotificationCenter.default.removeObserver(
            self,
            name: AVPlayerItem.playbackStalledNotification,
            object: item
        )
        observedItem = nil
    }

    /// Takes over observing the shared player from a view that goes away. Only
    /// the view that loads registers the item KVO, the periodic time observer
    /// and the end-of-item notification, so a view created before the item
    /// existed must take over, or the controller stops reporting position,
    /// buffering, play state and completion.
    func takeOverObservingSharedPlayer(manualQualitySelected: Bool) {
        guard let item = player?.currentItem else { return }

        // Keep a quality picked through the view that went away: set before the
        // observers, whose initial callback applies the viewport cap.
        if manualQualitySelected {
            self.manualQualitySelected = true
        }

        if observedItem !== item {
            addObservers(to: item)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(videoDidEnd),
                name: .AVPlayerItemDidPlayToEndTime,
                object: item
            )
        }

        if timeObserver == nil {
            setupPeriodicTimeObserver()
        }
    }

    /// Removes the player-level KVO registrations, if registered.
    func removePlayerStateObservers() {
        guard hasPlayerStateObservers else { return }
        player?.removeObserver(self, forKeyPath: "timeControlStatus")
        player?.removeObserver(self, forKeyPath: "externalPlaybackActive")
        hasPlayerStateObservers = false
    }

    /// Called just before this view drops its player (LRU eviction, see
    /// enforceTotalPlayerCap, and player removal on dispose): balances every
    /// registration made against the player and its item so the player
    /// deallocates cleanly, and resets the bookkeeping so a later re-load
    /// registers fresh observers on the revived player (handleLoad's recovery
    /// path). Idempotent.
    func prepareForPlayerEviction() {
        removeItemObservers()
        removePlayerStateObservers()

        if let timeObserver = timeObserver {
            player?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
    }

    public override func observeValue(
        forKeyPath keyPath: String?,
        of object: Any?,
        change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?
    ) {
        // Handle AVPlayerItem observations
        if let item = object as? AVPlayerItem {
            switch keyPath {
            case "status":
                switch item.status {
                case .readyToPlay:
                    // The legible group is normally resolved by now: apply a choice
                    // that was made while it wasn't, in case selecting it never
                    // produced a currentMediaSelection change of its own.
                    applyRecordedLegibleSelection()

                    // Only send isInitialized for new players, not for shared players
                    // Shared players already sent their state in the init
                    if !isSharedPlayer {
                        sendEvent("isInitialized")
                    }
                case .failed:
                    if willFallBackToVariant(after: item) || willFallBackToLowLatency(item) {
                        break
                    }

                    var data: [String: Any] = ["message": item.error?.localizedDescription ?? "Unknown"]
                    if let status = playerItemHTTPStatus(item) { data["httpStatus"] = status }
                    sendEvent("error", data: data)
                default: break
                }
            case "playbackBufferEmpty":
                // Only send buffering event when buffer is empty AND playback has stalled
                // This prevents false buffering events when the player has enough buffer to continue
                if item.isPlaybackBufferEmpty, let player = player {
                    // Only send buffering if the player is waiting to play (actually stalled)
                    // or if we're seeking (reasonForWaitingToPlay is not nil)
                    if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                        sendEvent("buffering")
                    }
                }
            case "playbackLikelyToKeepUp":
                // Buffer is ready (after loading, buffering or a seek): restore
                // the playback state, so seeking while paused ends buffering.
                // No "loading" first: a playing video would flash its play
                // button on every seek. Still waiting to play (rate set, not
                // playing yet): the timeControlStatus observer sends "play".
                if item.isPlaybackLikelyToKeepUp {
                    if let player = player {
                        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                            seekToLiveEdgeAndPlay()
                        } else if player.rate > 0 && player.timeControlStatus == .playing {
                            sendEvent("play")
                        } else if player.rate == 0 && player.timeControlStatus == .paused && player.reasonForWaitingToPlay == nil {
                            emitPausedOrBuffering(for: player)
                        }
                    }
                }
            case "playbackBufferFull":
                // playbackLikelyToKeepUp can stay false even with a full
                // buffer. Recover a waiting live player instead of sticking.
                if item.isPlaybackBufferFull, let player = player,
                   player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                    seekToLiveEdgeAndPlay()
                }
            case "presentationSize":
                // Display size (rotation already applied by AVFoundation), so the
                // Dart overlay can letterbox-match captions. Mirror the texture
                // renderer's payload shape.
                let size = item.presentationSize
                if size.width > 0 && size.height > 0 {
                    sendEvent("videoSize", data: [
                        "width": Double(size.width),
                        "height": Double(size.height),
                        "rotationCorrection": 0,
                    ])
                }
            case "currentMediaSelection":
                onLegibleSelectionChanged()
            default: break
            }
        }

        // Handle AVPlayer observations
        if let observedPlayer = object as? AVPlayer, observedPlayer == player {
            switch keyPath {
            case "timeControlStatus":
                guard let player = player else { return }

                // The texture frame pump only runs while playing (plus
                // one-shot expectFrame renders while paused)
                textureRenderer?.setRunning(player.timeControlStatus == .playing)

                switch player.timeControlStatus {
                case .playing:
                    self.userRequestedPause = false
                    // ALWAYS update Now Playing info when playback starts
                    // This ensures media controls show the correct info whether in normal view or PiP
                    var mediaInfo = currentMediaInfo

                    // Fallback: Try to retrieve from SharedPlayerManager if not available locally
                    if mediaInfo == nil, let controllerIdValue = controllerId {
                        mediaInfo = SharedPlayerManager.shared.getMediaInfo(for: controllerIdValue)
                        if mediaInfo != nil {
                            npLog("📱 [Observer] Retrieved media info from SharedPlayerManager for playback")
                            currentMediaInfo = mediaInfo // Update local copy
                        }
                    }

                    if let mediaInfo = mediaInfo {
                        npLog("📱 [Observer] Player started playing, updating Now Playing info for: \(mediaInfo["title"] ?? "Unknown")")
                        setupNowPlayingInfo(mediaInfo: mediaInfo)
                    } else {
                        npLog("⚠️ [Observer] No media info available when playing - media controls may not show correctly")
                    }

                    // Enable automatic PiP when playback starts (even from native controls)
                    // This ensures auto PiP works whether the user taps Flutter controls or native controls
                    if #available(iOS 14.2, *) {
                        if let controllerIdValue = controllerId {
                            // Check if there's already a primary view for this controller
                            let hasPrimaryView = SharedPlayerManager.shared.getPrimaryViewId(for: controllerIdValue) != nil

                            if !hasPrimaryView {
                                // No primary view set yet - this means the user started playback via native controls
                                // Set THIS view as primary
                                SharedPlayerManager.shared.setPrimaryView(viewId, for: controllerIdValue)
                                npLog("📱 [Observer] No primary view set, making this view (ViewId \(viewId)) primary for controller \(controllerIdValue)")
                            }

                            // Check if THIS view is the primary view for this controller
                            if SharedPlayerManager.shared.isPrimaryView(viewId, for: controllerIdValue) {
                                // For shared players, check the shared settings instead of instance variable
                                // This ensures the second view uses the same PiP settings as the first view
                                let shouldEnableAutoPiP: Bool
                                if let sharedSettings = SharedPlayerManager.shared.getPipSettings(for: controllerIdValue) {
                                    shouldEnableAutoPiP = sharedSettings.canStartPictureInPictureAutomatically
                                    npLog("📱 [Observer] Using shared PiP settings for controller \(controllerIdValue): \(shouldEnableAutoPiP)")
                                } else {
                                    shouldEnableAutoPiP = canStartPictureInPictureAutomatically
                                    npLog("📱 [Observer] Using instance PiP settings: \(shouldEnableAutoPiP)")
                                }

                                if shouldEnableAutoPiP {
                                    npLog("📱 [Observer] Enabling automatic PiP for controller \(controllerIdValue) (triggered by native controls)")
                                    SharedPlayerManager.shared.setAutomaticPiPEnabled(for: controllerIdValue, enabled: true)

                                    // Ensure media info is set again after enabling PiP
                                    // This guarantees media controls work correctly in PiP mode
                                    if let mediaInfo = currentMediaInfo {
                                        setupNowPlayingInfo(mediaInfo: mediaInfo)
                                        npLog("✅ [Observer] Media info updated for PiP mode")
                                    }
                                } else {
                                    npLog("📱 [Observer] Automatic PiP not enabled (canStartPictureInPictureAutomatically = false)")
                                }
                            } else {
                                npLog("📱 [Observer] Skipping auto PiP enable - this view (ViewId \(viewId)) is not primary for controller \(controllerIdValue)")
                            }
                        }
                    }

                    sendEvent("play")
                case .paused:
                    // Only send pause if not waiting to play (buffering)
                    // This prevents sending pause when seeking to unbuffered position
                    if player.reasonForWaitingToPlay == nil {
                        // DON'T disable automatic PiP on pause
                        // The system will handle when to trigger automatic PiP based on playback state
                        // Disabling it here causes issues:
                        // 1. When exiting manual PiP (video might pause during transition)
                        // 2. Prevents automatic PiP from working afterward
                        // The automatic PiP system already checks if video is playing before triggering
                        if #available(iOS 14.2, *) {
                            if let controllerIdValue = controllerId {
                                npLog("📱 [Observer] Video paused, but keeping automatic PiP state unchanged for controller \(controllerIdValue)")
                            }
                        }

                        emitPausedOrBuffering(for: player)
                    }
                case .waitingToPlayAtSpecifiedRate:
                    // Player is buffering, event already sent by playbackBufferEmpty observer
                    break
                @unknown default:
                    break
                }
            case "externalPlaybackActive":
                guard let player = player else { return }
                let isActive = player.isExternalPlaybackActive

                if isActive {
                    // When AirPlay connects, try to get device name with multiple retry attempts
                    npLog("🎯 AVPlayer externalPlaybackActive changed to: \(isActive)")

                    // The receiver (TV) renders beyond the inline view's size:
                    // lift the viewport quality cap while external playback is on
                    liftViewportCap()

                    // Try to get device name immediately
                    let deviceName = getAirPlayDeviceName()
                    npLog("📱 Initial device name check: \(deviceName ?? "nil")")

                    // Send initial event (might have deviceName or might be nil)
                    var eventData: [String: Any] = ["isConnected": isActive, "isConnecting": false]
                    if let deviceName = deviceName {
                        eventData["deviceName"] = deviceName
                    }

                    // Send through per-view event channel (legacy)
                    sendEvent("airPlayConnectionChanged", data: eventData)

                    // Send through controller-level event channel (persists when views disposed)
                    if let controllerIdValue = controllerId {
                        SharedPlayerManager.shared.sendControllerEvent(
                            "airPlayConnectionChanged",
                            data: eventData,
                            for: controllerIdValue
                        )
                    }

                    // If device name is nil, retry multiple times with increasing delays
                    if deviceName == nil {
                        npLog("⏳ Device name not available yet, starting retry sequence...")
                        retryGetAirPlayDeviceName(attempt: 1, maxAttempts: 4)
                    }
                } else {
                    // Disconnected from AirPlay
                    npLog("🎯 AVPlayer externalPlaybackActive changed to: \(isActive)")

                    // Back to local rendering: restore the viewport quality cap
                    applyViewportCapIfAppropriate()

                    var eventData: [String: Any] = ["isConnected": false, "isConnecting": false]

                    // Send through per-view event channel (legacy)
                    sendEvent("airPlayConnectionChanged", data: eventData)

                    // Send through controller-level event channel (persists when views disposed)
                    if let controllerIdValue = controllerId {
                        SharedPlayerManager.shared.sendControllerEvent(
                            "airPlayConnectionChanged",
                            data: eventData,
                            for: controllerIdValue
                        )
                    }
                }
            default: break
            }
        }

        // Note: AirPlay availability changes are observed by the app-wide
        // route detector in SharedPlayerManager, which fans the event out to
        // all per-view and controller-level channels.
    }

    /// Distinguishes a silent buffer stall from a deliberate user pause.
    func emitPausedOrBuffering(for player: AVPlayer) {
        guard player.reasonForWaitingToPlay == nil, !isPipCurrentlyActive else { return }
        let item = player.currentItem
        let stalled = !userRequestedPause
            && (item?.isPlaybackBufferEmpty == true
                || item?.isPlaybackLikelyToKeepUp == false)
        if stalled, let item = item, item.status != .failed {
            sendEvent("buffering")
        } else {
            sendEvent("pause")
        }
    }

    @objc func playerItemDidStall(notification: Notification) {
        sendEvent("buffering")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self = self, let player = self.player else { return }
            if player.timeControlStatus != .playing {
                self.seekToLiveEdgeAndPlay()
            }
        }
    }

    /// Seeks a stalled live player back to the live edge and resumes playback.
    func seekToLiveEdgeAndPlay() {
        guard !isRecoveringFromStall, let player = player, let item = player.currentItem else { return }
        guard item.duration.isIndefinite, !isPipCurrentlyActive, !userRequestedPause else {
            player.play()
            return
        }
        isRecoveringFromStall = true
        guard let window = liveSeekableWindow(of: item) else {
            player.play()
            isRecoveringFromStall = false
            return
        }
        let edge = CMTimeRangeGetEnd(window)
        let target = CMTimeMaximum(window.start, CMTimeSubtract(edge, CMTime(seconds: 2, preferredTimescale: 600)))
        let rate = desiredPlaybackSpeed
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self, let player = self.player else { return }
                self.textureRenderer?.expectFrame()
                player.play()
                player.rate = rate
                self.isRecoveringFromStall = false
                self.updateNowPlayingPlaybackTime()
            }
        }
    }

    @objc func playerItemFailedToPlay(notification: Notification) {
        // AVPlayerItem notifications may be posted on any thread.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.playerItemFailedToPlay(notification: notification)
            }
            return
        }

        let item = notification.object as? AVPlayerItem ?? player?.currentItem
        var data: [String: Any] = ["message": "Unknown error"]
        if let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error {
            data["message"] = error.localizedDescription
        }
        if let status = playerItemHTTPStatus(item) { data["httpStatus"] = status }
        sendEvent("error", data: data)
    }

    @objc func videoDidEnd() {
        // AVPlayerItem notifications may be posted on any thread.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.videoDidEnd()
            }
            return
        }

        if enableLooping {
            // For smooth looping, seek to beginning and continue playing
            player?.seek(to: .zero) { [weak self] finished in
                if finished {
                    // Continue playing for seamless loop
                    self?.player?.play()
                }
            }
            // Don't send completed event when looping to match Android behavior
            // (Android with REPEAT_MODE_ONE doesn't reach STATE_ENDED)
        } else {
            // Completed first: pause() reports "pause" right away (KVO), and
            // that rewind isn't news after the end. Android sends completed
            // before its rewind too.
            sendEvent("completed")
            // Reset video to the beginning and pause
            player?.seek(to: .zero)
            player?.pause()
        }
    }

    // MARK: - AirPlay Route Detection

    /// Gets the name of the currently connected AirPlay device
    func getAirPlayDeviceName() -> String? {
        let audioSession = AVAudioSession.sharedInstance()
        let currentRoute = audioSession.currentRoute

        npLog("🔍 Checking audio route for AirPlay device")
        npLog("   - Route description: \(currentRoute)")
        npLog("   - Output count: \(currentRoute.outputs.count)")
        npLog("   - Input count: \(currentRoute.inputs.count)")

        // Look for AirPlay output in the current route
        for (index, output) in currentRoute.outputs.enumerated() {
            npLog("   - Output[\(index)]: type=\(output.portType.rawValue), name='\(output.portName)', uid=\(output.uid)")

            // AirPlay outputs have port type .airPlay
            if output.portType == .airPlay {
                npLog("✅ Found AirPlay device at output[\(index)]: '\(output.portName)'")
                return output.portName
            }
        }

        // Log all output types we found for debugging
        let outputTypes = currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ", ")
        npLog("⚠️ No AirPlay device found. Current output types: [\(outputTypes)]")

        // Also check if video is being sent via AirPlay but audio route hasn't updated
        if let player = player, player.isExternalPlaybackActive {
            npLog("ℹ️ Note: Player shows externalPlaybackActive=true but no AirPlay in audio route")
            npLog("   This may indicate video-only AirPlay where audio route lags behind")
        }

        return nil
    }

    /// Retries getting the AirPlay device name with exponential backoff
    ///
    /// This function recursively retries getting the device name because iOS sometimes
    /// takes time to update the audio route when AirPlay video streaming starts.
    ///
    /// - Parameters:
    ///   - attempt: Current attempt number (1-based)
    ///   - maxAttempts: Maximum number of retry attempts
    func retryGetAirPlayDeviceName(attempt: Int, maxAttempts: Int) {
        guard attempt <= maxAttempts else {
            npLog("❌ Failed to get device name after \(maxAttempts) attempts")
            return
        }

        // Calculate delay with exponential backoff: 0.1s, 0.3s, 0.6s, 1.0s
        let delay: Double
        switch attempt {
        case 1: delay = 0.1
        case 2: delay = 0.3
        case 3: delay = 0.6
        default: delay = 1.0
        }

        npLog("🔄 Retry attempt \(attempt)/\(maxAttempts) - waiting \(delay)s...")

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self else { return }

            let deviceName = self.getAirPlayDeviceName()
            npLog("🔍 Attempt \(attempt) result: \(deviceName ?? "still nil")")

            if let deviceName = deviceName {
                // Success! Send event with device name
                npLog("✅ Device name found on attempt \(attempt): \(deviceName)")
                var eventData: [String: Any] = ["isConnected": true, "isConnecting": false]
                eventData["deviceName"] = deviceName

                // Send through per-view event channel (legacy)
                self.sendEvent("airPlayConnectionChanged", data: eventData)

                // Send through controller-level event channel (persists when views disposed)
                if let controllerIdValue = self.controllerId {
                    SharedPlayerManager.shared.sendControllerEvent(
                        "airPlayConnectionChanged",
                        data: eventData,
                        for: controllerIdValue
                    )
                }
            } else if attempt < maxAttempts {
                // Try again
                self.retryGetAirPlayDeviceName(attempt: attempt + 1, maxAttempts: maxAttempts)
            } else {
                // Exhausted all retries
                npLog("⚠️ Device name still not available after \(maxAttempts) attempts")
                // Send event without device name - the Dart caching layer will handle it
                var eventData: [String: Any] = ["isConnected": true, "isConnecting": false]

                // Send through per-view event channel (legacy)
                self.sendEvent("airPlayConnectionChanged", data: eventData)

                // Send through controller-level event channel (persists when views disposed)
                if let controllerIdValue = self.controllerId {
                    SharedPlayerManager.shared.sendControllerEvent(
                        "airPlayConnectionChanged",
                        data: eventData,
                        for: controllerIdValue
                    )
                }
            }
        }
    }

    /// Handles audio route changes to detect AirPlay device changes
    @objc func handleAudioRouteChange(notification: Notification) {
        // Route changes are posted on a background thread; the handler reads
        // the player and SharedPlayerManager, which are main-thread only.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.handleAudioRouteChange(notification: notification)
            }
            return
        }

        npLog("🔔 Audio route change notification received")

        // Log the reason for the route change
        if let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt {
            let reasonString: String
            switch AVAudioSession.RouteChangeReason(rawValue: reason) {
            case .newDeviceAvailable: reasonString = "NewDeviceAvailable"
            case .oldDeviceUnavailable: reasonString = "OldDeviceUnavailable"
            case .categoryChange: reasonString = "CategoryChange"
            case .override: reasonString = "Override"
            case .wakeFromSleep: reasonString = "WakeFromSleep"
            case .noSuitableRouteForCategory: reasonString = "NoSuitableRouteForCategory"
            case .routeConfigurationChange: reasonString = "RouteConfigurationChange"
            default: reasonString = "Unknown(\(reason))"
            }
            npLog("   - Reason: \(reasonString)")
        }

        guard let player = player else { return }

        let deviceName = getAirPlayDeviceName()
        let isPlayerActive = player.isExternalPlaybackActive

        // Use same logic as initial state check:
        // We're connected if EITHER the player is using AirPlay OR device is in audio route
        let isSystemActive = deviceName != nil
        let isConnected = isPlayerActive || isSystemActive

        // Determine if we're in a connecting state:
        // - AirPlay device is present in audio route (systemActive)
        // - But player hasn't started streaming yet (!playerActive)
        // - AND we consider this "connected" at system level (isConnected)
        let isConnecting = isSystemActive && !isPlayerActive && isConnected

        // Only send events for AirPlay-related changes
        if deviceName != nil || isPlayerActive {
            npLog("📡 AirPlay state change detected:")
            npLog("   - Device: \(deviceName ?? "none")")
            npLog("   - Player active: \(isPlayerActive)")
            npLog("   - System active: \(isSystemActive)")
            npLog("   - Connected: \(isConnected)")
            npLog("   - Connecting: \(isConnecting)")

            var eventData: [String: Any] = [
                "isConnected": isConnected,
                "isConnecting": isConnecting
            ]
            if let deviceName = deviceName {
                eventData["deviceName"] = deviceName
            }

            // Send through per-view event channel (legacy)
            sendEvent("airPlayConnectionChanged", data: eventData)

            // Send through controller-level event channel (persists when views disposed)
            if let controllerIdValue = controllerId {
                SharedPlayerManager.shared.sendControllerEvent(
                    "airPlayConnectionChanged",
                    data: eventData,
                    for: controllerIdValue
                )
            }
        } else {
            npLog("   - No AirPlay-related changes (device=nil, playerActive=false)")
        }
    }
}

// MARK: - Twitch stitched-ad detection

extension VideoPlayerView: AVPlayerItemMetadataCollectorPushDelegate {
    public func metadataCollector(
        _ metadataCollector: AVPlayerItemMetadataCollector,
        didCollect metadataGroups: [AVDateRangeMetadataGroup],
        indexesOfNewGroups: IndexSet,
        indexesOfModifiedGroups: IndexSet
    ) {
        let defaultAdPodDuration: TimeInterval = 90
        var ranges: [TwitchAdRange] = []
        for group in metadataGroups {
            let isStitchedAd = group.classifyingLabel == "twitch-stitched-ad"
                || group.uniqueID?.hasPrefix("stitched-ad-") == true
                || group.items.contains {
                    (($0.key as? String) ?? "").hasPrefix("X-TV-TWITCH-AD-")
                }
            guard isStitchedAd else { continue }

            let start = group.startDate
            let end = group.endDate
                ?? Self.adAttributeDouble(
                    from: group.items,
                    key: "X-TV-TWITCH-AD-POD-FILLED-DURATION"
                ).map { start.addingTimeInterval($0) }
                ?? Self.adAttributeDouble(
                    from: group.items,
                    key: "DURATION"
                ).map { start.addingTimeInterval($0) }
                ?? start.addingTimeInterval(defaultAdPodDuration)
            let position = max(1, Self.adAttributeInt(from: group.items, key: "X-TV-TWITCH-AD-POD-POSITION") + 1)
            let total = max(1, Self.adAttributeInt(from: group.items, key: "X-TV-TWITCH-AD-POD-LENGTH"))
            ranges.append(TwitchAdRange(start: start, end: end, position: position, total: total))
        }
        adBreakRanges = ranges
        updateAdBreakState()
    }

    static func adAttributeDouble(
        from items: [AVMetadataItem],
        key expected: String
    ) -> TimeInterval? {
        for item in items {
            guard let key = item.key as? String, key == expected else { continue }
            if let value = (item.value as? NSNumber)?.doubleValue {
                return value
            }
            if let string = item.stringValue ?? (item.value as? String),
               let value = TimeInterval(string) {
                return value
            }
        }
        return nil
    }

    static func adAttributeInt(from items: [AVMetadataItem], key expected: String) -> Int {
        for item in items {
            guard let key = item.key as? String, key == expected else { continue }
            if let value = item.value as? NSNumber {
                return value.intValue
            }
            if let string = item.stringValue ?? (item.value as? String), let value = Int(string) {
                return value
            }
        }
        return 0
    }

    /// Emits stitched-ad state and countdown updates on transitions, driven by
    /// the metadata collector and the periodic time observer.
    func updateAdBreakState() {
        guard let item = player?.currentItem, let now = item.currentDate() else {
            emitAdBreakInactiveIfNeeded()
            return
        }
        let active = adBreakRanges.first { now >= $0.start && now < $0.end }
        let remainingMs: Int
        let key: String
        if let active = active {
            let remaining = max(0, active.end.timeIntervalSince(now))
            remainingMs = Int((remaining * 1000).rounded())
            key = "\(active.position)/\(active.total)/\(Int(ceil(remaining)))"
        } else {
            remainingMs = 0
            key = "inactive"
        }
        guard key != lastAdBreakKey else { return }
        lastAdBreakKey = key
        if let active = active {
            let durationMs = Int((active.end.timeIntervalSince(active.start) * 1000).rounded())
            sendEvent("adBreakChanged", data: [
                "isActive": true,
                "position": active.position,
                "total": active.total,
                "remainingMs": remainingMs,
                "durationMs": durationMs
            ])
        } else {
            sendEvent("adBreakChanged", data: ["isActive": false])
        }
    }

    private func emitAdBreakInactiveIfNeeded() {
        guard lastAdBreakKey != "inactive" else { return }
        lastAdBreakKey = "inactive"
        sendEvent("adBreakChanged", data: ["isActive": false])
    }
}
