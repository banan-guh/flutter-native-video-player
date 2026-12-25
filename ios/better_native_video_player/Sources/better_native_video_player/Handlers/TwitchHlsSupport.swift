import AVFoundation
import Flutter
import Foundation

/// Opt-in low-latency settings mirrored from Dart's
/// NativeVideoPlayerLowLatencyConfig.
struct TwitchLowLatencyConfig: Equatable {
    var enabled: Bool = false
    var targetOffsetMs: Int = 2000
    var minOffsetMs: Int = 1000
    var maxOffsetMs: Int = 30000
    var minPlaybackSpeed: Double = 0.97
    var maxPlaybackSpeed: Double = 1.03
    var maxPrefetchSegments: Int = 1
    var minBufferMs: Int = 2000
    var maxBufferMs: Int = 10000
    var bufferForPlaybackMs: Int = 1000
    var bufferForPlaybackAfterRebufferMs: Int = 1500

    static let disabled = TwitchLowLatencyConfig()

    static func fromMap(_ map: [String: Any]?) -> TwitchLowLatencyConfig {
        guard let map = map else { return .disabled }
        var config = TwitchLowLatencyConfig()
        config.enabled = map["enabled"] as? Bool ?? false
        if let value = map["targetOffsetMs"] as? NSNumber { config.targetOffsetMs = value.intValue }
        if let value = map["minOffsetMs"] as? NSNumber { config.minOffsetMs = value.intValue }
        if let value = map["maxOffsetMs"] as? NSNumber { config.maxOffsetMs = value.intValue }
        if let value = map["minPlaybackSpeed"] as? NSNumber { config.minPlaybackSpeed = value.doubleValue }
        if let value = map["maxPlaybackSpeed"] as? NSNumber { config.maxPlaybackSpeed = value.doubleValue }
        if let value = map["maxPrefetchSegments"] as? NSNumber { config.maxPrefetchSegments = value.intValue }
        if let value = map["minBufferMs"] as? NSNumber { config.minBufferMs = value.intValue }
        if let value = map["maxBufferMs"] as? NSNumber { config.maxBufferMs = value.intValue }
        if let value = map["bufferForPlaybackMs"] as? NSNumber { config.bufferForPlaybackMs = value.intValue }
        if let value = map["bufferForPlaybackAfterRebufferMs"] as? NSNumber {
            config.bufferForPlaybackAfterRebufferMs = value.intValue
        }
        return config
    }
}

/// One stitched-ad range parsed from an HLS date range.
struct TwitchAdRange {
    let start: Date
    let end: Date
    let position: Int
    let total: Int
}

/// Rewrites Twitch live HLS playlists through AVAssetResourceLoader so AVPlayer
/// can play near the live edge.
///
/// Playlist rewriting and prefetch promotion are adapted from
/// tommyxchow/flutter-native-video-player (frosty-patches), MIT License,
/// Copyright (c) 2025 Better Native Video Player Contributors.
final class TwitchHlsResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    static let proxySchemeHttps = "ermchat-twitch-https"
    static let proxySchemeHttp = "ermchat-twitch-http"

    private static let prefetchTag = "#EXT-X-TWITCH-PREFETCH:"
    private static let extinfTag = "#EXTINF:"
    private static let targetDurationTag = "#EXT-X-TARGETDURATION:"
    private static let defaultSegmentDuration = "2.000"

    let queue = DispatchQueue(label: "io.github.bananguh.twitch-hls-resource-loader")

    private let headers: [String: String]?
    private let maxPrefetchSegments: Int
    private var didLogRewrite = false

    init(headers: [String: String]?, maxPrefetchSegments: Int) {
        self.headers = headers
        self.maxPrefetchSegments = Swift.max(0, maxPrefetchSegments)
        super.init()
    }

    func proxyURL(for url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = scheme == "https" ? Self.proxySchemeHttps : Self.proxySchemeHttp
        return components?.url
    }

    func originalURL(from url: URL) -> URL? {
        let scheme: String
        switch url.scheme?.lowercased() {
        case Self.proxySchemeHttps:
            scheme = "https"
        case Self.proxySchemeHttp:
            scheme = "http"
        default:
            return nil
        }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = scheme
        return components?.url
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let requestURL = loadingRequest.request.url,
              let original = originalURL(from: requestURL)
        else {
            return false
        }

        var request = URLRequest(url: original)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        headers?.forEach { key, value in
            request.setValue(value, forHTTPHeaderField: key)
        }

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            self.queue.async {
                if loadingRequest.isCancelled { return }
                if let error = error {
                    npLog("LowLatency: playlist request failed: \(error.localizedDescription)")
                    loadingRequest.finishLoading(with: error)
                    return
                }
                guard let data = data else {
                    npLog("LowLatency: playlist request returned no data")
                    loadingRequest.finishLoading(with: URLError(.badServerResponse))
                    return
                }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    npLog("LowLatency: playlist request HTTP \(http.statusCode)")
                    loadingRequest.finishLoading(with: URLError(.badServerResponse))
                    return
                }
                let finalURL = response?.url ?? original
                let text = String(data: data, encoding: .utf8) ?? ""
                let rewritten = self.rewritePlaylist(text, baseURL: finalURL)
                if !self.didLogRewrite && rewritten != text {
                    self.didLogRewrite = true
                    npLog("LowLatency: rewrote playlist for \(original.host ?? "stream")")
                }
                let output = rewritten.data(using: .utf8) ?? data
                if let contentRequest = loadingRequest.contentInformationRequest {
                    contentRequest.contentType = "application/vnd.apple.mpegurl"
                    contentRequest.contentLength = Int64(output.count)
                    contentRequest.isByteRangeAccessSupported = false
                }
                loadingRequest.dataRequest?.respond(with: output)
                loadingRequest.finishLoading()
            }
        }.resume()
        return true
    }

    /// Rewrites one playlist response. Master playlists route playlist URIs
    /// back through this loader. Media playlists resolve segment URLs to direct
    /// HTTP(S) URLs and, when opted in, promote Twitch prefetch segments and
    /// lower target duration to match the real segment cadence.
    func rewritePlaylist(_ text: String, baseURL: URL) -> String {
        guard text.contains("#EXTM3U") else { return text }
        let lines = text.components(separatedBy: "\n")
        let isMaster = text.contains("#EXT-X-STREAM-INF")
        if isMaster {
            return rewriteMasterPlaylist(lines, baseURL: baseURL)
        }
        return rewriteMediaPlaylist(lines, baseURL: baseURL)
    }

    private func rewriteMasterPlaylist(_ lines: [String], baseURL: URL) -> String {
        var out: [String] = []
        var awaitingVariantURI = false
        for line in lines {
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                out.append(rewriteURIAttributes(in: line, baseURL: baseURL, routeThroughProxy: true))
                awaitingVariantURI = true
                continue
            }
            if line.hasPrefix("#") {
                out.append(rewriteURIAttributes(in: line, baseURL: baseURL, routeThroughProxy: true))
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if awaitingVariantURI && !trimmed.isEmpty {
                awaitingVariantURI = false
                if let resolved = resolve(trimmed, baseURL: baseURL),
                   let proxied = proxyURL(for: resolved) {
                    out.append(proxied.absoluteString)
                } else {
                    out.append(line)
                }
                continue
            }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    private func rewriteMediaPlaylist(_ lines: [String], baseURL: URL) -> String {
        let hasPrefetch = lines.contains { $0.hasPrefix(Self.prefetchTag) }
        let lowLatencyRewrite = hasPrefetch && maxPrefetchSegments > 0

        let duration: String
        if let lastExtinf = lines.last(where: { $0.hasPrefix(Self.extinfTag) }) {
            let raw = String(lastExtinf.dropFirst(Self.extinfTag.count))
                .split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                .first
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            duration = raw.isEmpty ? Self.defaultSegmentDuration : raw
        } else {
            duration = Self.defaultSegmentDuration
        }
        let reloadTarget = String(max(1, Int(ceil(Double(duration) ?? 2.0))))

        var out: [String] = []
        var promoted = 0
        for line in lines {
            if line.hasPrefix(Self.prefetchTag) {
                if !lowLatencyRewrite { out.append(line); continue }
                let rawURL = String(line.dropFirst(Self.prefetchTag.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if rawURL.isEmpty { continue }
                if promoted < maxPrefetchSegments {
                    if let resolved = resolve(rawURL, baseURL: baseURL) {
                        out.append("\(Self.extinfTag)\(duration),")
                        out.append(resolved.absoluteString)
                        promoted += 1
                    }
                }
                continue
            }
            if line.hasPrefix(Self.targetDurationTag) {
                if lowLatencyRewrite {
                    out.append("\(Self.targetDurationTag)\(reloadTarget)")
                } else {
                    out.append(line)
                }
                continue
            }
            if line.hasPrefix("#EXT-X-DATERANGE") {
                out.append(line)
                continue
            }
            if line.hasPrefix("#") {
                out.append(resolveURIAttributesDirect(in: line, baseURL: baseURL))
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                out.append(line)
                continue
            }
            if let resolved = resolve(trimmed, baseURL: baseURL) {
                out.append(resolved.absoluteString)
            } else {
                out.append(line)
            }
        }
        return out.joined(separator: "\n")
    }

    private func resolve(_ value: String, baseURL: URL) -> URL? {
        URL(string: value, relativeTo: baseURL)?.absoluteURL
    }

    private func rewriteURIAttributes(
        in line: String,
        baseURL: URL,
        routeThroughProxy: Bool
    ) -> String {
        guard line.contains("URI=\"") else { return line }
        var result = line
        let pattern = "URI=\"([^\"]+)\""
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return line }
        let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result))
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: result)
            else { continue }
            let raw = String(result[range])
            guard let resolved = resolve(raw, baseURL: baseURL) else { continue }
            let replacement: String
            if routeThroughProxy,
               resolved.path.lowercased().contains(".m3u8"),
               let proxied = proxyURL(for: resolved) {
                replacement = proxied.absoluteString
            } else {
                replacement = resolved.absoluteString
            }
            result.replaceSubrange(range, with: replacement)
        }
        return result
    }

    private func resolveURIAttributesDirect(in line: String, baseURL: URL) -> String {
        rewriteURIAttributes(in: line, baseURL: baseURL, routeThroughProxy: false)
    }
}


extension VideoPlayerView {
    /// Builds the asset for a load or a low-latency toggle. With the proxy
    /// enabled, HLS playlist requests go through the resource loader while
    /// segments stay direct HTTP(S) requests.
    func makeAsset(
        for url: URL,
        headers: [String: String]?,
        useLowLatencyProxy: Bool
    ) -> AVURLAsset {
        playlistResourceLoader = nil
        let options: [String: Any]? = headers.map {
            ["AVURLAssetHTTPHeaderFieldsKey": $0] as [String: Any]
        }
        if useLowLatencyProxy {
            let loader = TwitchHlsResourceLoader(
                headers: headers,
                maxPrefetchSegments: lowLatencyConfig.maxPrefetchSegments
            )
            if let proxyURL = loader.proxyURL(for: url) {
                let asset: AVURLAsset
                if let options = options {
                    asset = AVURLAsset(url: proxyURL, options: options)
                } else {
                    asset = AVURLAsset(url: proxyURL)
                }
                asset.resourceLoader.setDelegate(loader, queue: loader.queue)
                playlistResourceLoader = loader
                npLog("LowLatency: using HLS playlist proxy for \(url.host ?? "stream")")
                return asset
            }
        }
        if let options = options {
            return AVURLAsset(url: url, options: options)
        }
        return AVURLAsset(url: url)
    }

    func applyLowLatencyLiveOffset(to item: AVPlayerItem) {
        guard lowLatencyConfig.enabled else { return }
        if #available(iOS 13.0, *) {
            item.configuredTimeOffsetFromLive = CMTime(
                value: CMTimeValue(lowLatencyConfig.targetOffsetMs),
                timescale: 1000
            )
            item.automaticallyPreservesTimeOffsetFromLive = true
        }
    }

    func handleSetLowLatencyConfig(call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any] else {
            result(nil)
            return
        }
        let config = TwitchLowLatencyConfig.fromMap(args["config"] as? [String: Any])
        let old = lowLatencyConfig
        guard old != config else {
            result(nil)
            return
        }
        lowLatencyConfig = config

        // Offset-only change on an already-enabled item: update in place.
        if old.enabled && config.enabled
            && old.maxPrefetchSegments == config.maxPrefetchSegments
        {
            if let item = player?.currentItem {
                applyLowLatencyLiveOffset(to: item)
            }
            result(nil)
            return
        }

        // Switching proxy vs plain URL (or prefetch count) needs a fresh asset,
        // because the resource loader is bound to the AVURLAsset.
        guard isCurrentLoadHls, !lastLoadHadDrm,
              let url = lastLoadUrl, player?.currentItem != nil
        else {
            result(nil)
            return
        }
        let asset = makeAsset(
            for: url,
            headers: lastLoadHeaders,
            useLowLatencyProxy: config.enabled
        )
        let newItem = AVPlayerItem(asset: asset)
        if let preferredForwardBufferDuration = preferredForwardBufferDuration {
            newItem.preferredForwardBufferDuration = preferredForwardBufferDuration
        }
        if qualityForViewport, let size = viewportCapSize,
           fullscreenPlayerViewController == nil,
           !(player?.isExternalPlaybackActive ?? false),
           !manualQualitySelected {
            newItem.preferredMaximumResolution = size
        }
        applyLowLatencyLiveOffset(to: newItem)
        let previousTime = player?.currentTime() ?? .zero
        let wasPlaying = player?.timeControlStatus == .playing
        player?.replaceCurrentItem(with: newItem)
        addObservers(to: newItem)
        applyEmbeddedTextScale()
        setupPeriodicTimeObserver()
        if previousTime.isValid && previousTime.seconds.isFinite && previousTime.seconds > 0 {
            player?.seek(to: previousTime, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
        }
        if wasPlaying {
            player?.play()
            player?.rate = desiredPlaybackSpeed
        }
        npLog("LowLatency: rebuilt item enabled=\(config.enabled)")
        result(nil)
    }
}


extension VideoPlayerView {
    static let lowLatencyFallbackKey = "isLowLatencyFallback"

    func willFallBackToLowLatency(_ item: AVPlayerItem) -> Bool {
        usedLowLatencyProxy && player?.currentItem === item
    }

    /// If the proxied low-latency asset fails to load, retry the same source
    /// without the proxy so playback still starts at normal latency.
    func loadLowLatencyFallback(
        call: FlutterMethodCall,
        result: @escaping FlutterResult
    ) {
        guard var arguments = call.arguments as? [String: Any] else {
            result(FlutterError(code: "LOAD_ERROR", message: "Invalid fallback arguments", details: nil))
            return
        }
        npLog("LowLatency: proxy item failed, retrying without low-latency proxy")
        arguments.removeValue(forKey: "lowLatencyConfig")
        arguments[Self.lowLatencyFallbackKey] = true
        handleLoad(
            call: FlutterMethodCall(methodName: call.method, arguments: arguments),
            result: result
        )
    }
}
