import AppKit
import AtmosCore
import CoreVideo
import Metal
import os
import UniformTypeIdentifiers
import WebKit

/// Runs a web page out of sight and takes pictures of it, so that it can be drawn like any other scene, even while locked.
final class WebSource: FrameSource, @unchecked Sendable {
    private struct Shared { var newest: CVPixelBuffer?, inFlight = 0, lastAsk = 0.0, lastUse = 0.0, isPaused = false, lastPointer = SIMD2<Float>() }
    private let shared = OSAllocatedUnfairLock(uncheckedState: Shared())
    private let buffers: PictureBuffers
    private var latest: (any MTLTexture)?
    private let opened = CACurrentMediaTime()
    private let copying = DispatchQueue(label: "io.github.noahahoward.atmos.web", qos: .userInteractive)
    /// Touched only on the main thread.
    private var stage: WebStage?

    init(_ reference: MediaReference, library: MediaLibrary, device: any MTLDevice) {
        buffers = PictureBuffers(device: device)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.stage = WebStage(reference, library: library) } }
    }

    deinit {
        nonisolated(unsafe) let stage = stage
        DispatchQueue.main.async { MainActor.assumeIsolated { stage?.close() } }
    }

    func picture(_ context: FrameContext, _ options: ResolvedOptions) -> (any MTLTexture)? {
        let now = CACurrentMediaTime(), size = CGSize(width: Double(context.size.x / context.scale), height: Double(context.size.y / context.scale))
        // Even behind windows, let the page start and have something to show.
        let isIdle = context.isIdle && latest != nil && now - opened > 12
        // Pages draw at most 60 pictures a second, and two at a time keep up with that.
        let (pixels, isDue, isWaking) = shared.withLockUnchecked { state in
            if !isIdle { state.lastUse = now }
            let isWaking = state.isPaused && !isIdle
            if isWaking { state.isPaused = false }
            let isDue = !isIdle && state.inFlight < 2 && now - state.lastAsk > 1.0 / 66
            if isDue { state.inFlight += 1; state.lastAsk = now }
            defer { state.newest = nil }
            return (state.newest, isDue, isWaking)
        }
        if let pixels { latest = buffers.texture(pixels) ?? latest }
        if isDue {
            let share = options.text("quality") == "sharp" ? 1 : 0.66, pointer = options.bool("pointer") && !context.isCalm ? context.pointer : nil
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.shoot(size: size, share: share, pointer: pointer, isWaking: isWaking) } }
        }
        return latest
    }

    @MainActor private func shoot(size: CGSize, share: Double, pointer: SIMD2<Float>?, isWaking: Bool) {
        guard let stage else { return shared.withLockUnchecked { $0.inFlight -= 1 } }
        if isWaking { stage.resume() }
        stage.resize(to: size)
        if let pointer, shared.withLockUnchecked({ state in defer { state.lastPointer = pointer }; return state.lastPointer != pointer }) { stage.movePointer(pointer) }
        stage.shoot(width: size.width * share) { [weak self] image in
            guard let self else { return }
            guard let image else { return self.shared.withLockUnchecked { $0.inFlight -= 1 } }
            nonisolated(unsafe) let taken = image
            self.copying.async {
                let pixels = Self.copy(taken)
                self.shared.withLockUnchecked { state in
                    state.inFlight -= 1
                    if let pixels { state.newest = pixels }
                }
            }
        }
        // Rest once nobody has looked for a while.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.shared.withLockUnchecked({ state in
                    guard !state.isPaused, CACurrentMediaTime() - state.lastUse > 1.8 else { return false }
                    state.isPaused = true
                    return true
                }) else { return }
                self.stage?.pause()
            }
        }
    }

    private static func copy(_ image: CGImage) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, attributes, &made)
        guard let pixels = made else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        DrawingTurn.take { context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
        return pixels
    }
}

/// The web view, in a window placed beyond every display.
@MainActor final class WebStage: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    private let web: WKWebView, window: NSWindow
    private let reference: MediaReference
    private let page: PageFiles?
    private var retry: DispatchWorkItem?, attempts = 0
    private var wantsToPlay = true, showsAll = false
    private let clip: PlayerClip?
    /// Hears what YouTube's player says: "loading", "playing", "turn" when it is about to go back to the start, "at", "state" or "error"
    /// and a number.
    var onPlayer: ((String) -> Void)?
    var size: CGSize { web.frame.size }

    init(_ reference: MediaReference, library: MediaLibrary, clip: PlayerClip? = nil) {
        self.reference = reference
        self.clip = clip
        let settings = WKWebViewConfiguration(), bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
        settings.websiteDataStore = .nonPersistent()
        settings.mediaTypesRequiringUserActionForPlayback = []
        settings.preferences.javaScriptCanOpenWindowsAutomatically = false
        settings.defaultWebpagePreferences.preferredContentMode = .desktop
        page = reference.kind == .page ? PageFiles(folder: library.folder.appending(path: String(reference.place.split(separator: "/")[0]))) : nil
        if let page { settings.setURLSchemeHandler(page, forURLScheme: PageFiles.scheme) }
        settings.userContentController.addUserScript(WKUserScript(source: Self.helpers, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: bounds, configuration: settings)
        window = DeafWindow(contentRect: CGRect(x: -30_000, y: -30_000, width: bounds.width, height: bounds.height), styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        settings.userContentController.add(WeakHandler(self), name: "atmos")
        window.contentView = web
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        web.navigationDelegate = self
        web.uiDelegate = self
        // Out of sight, WebKit would otherwise stop the page. Private, so check that it exists.
        let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if web.responds(to: selector) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(web.method(for: selector), to: Setter.self)(web, selector, false)
        }
        window.orderBack(nil)
        load()
    }

    func close() {
        retry?.cancel()
        web.stopLoading()
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        window.contentView = nil
        window.close()
    }

    private func load() {
        if let clip {
            // YouTube asks apps to say who is playing its videos.
            onPlayer?("loading")
            web.loadHTMLString(Self.player(clip, from: PlayerMemory.position(in: clip) ?? clip.start), baseURL: URL(string: "https://io.github.noahahoward.atmos"))
        } else if reference.kind == .link, let url = URL(string: reference.place) {
            web.load(URLRequest(url: url))
        } else if let page {
            let entry = reference.place.split(separator: "/").dropFirst().joined(separator: "/")
            web.load(URLRequest(url: page.address(of: entry)))
        }
    }

    func resize(to size: CGSize) {
        guard size.width >= 1, size.height >= 1, abs(size.width - web.frame.width) > 0.5 || abs(size.height - web.frame.height) > 0.5 else { return }
        window.setContentSize(size)
    }

    func pause() { web.setAllMediaPlaybackSuspended(true); window.orderOut(nil) }
    func resume() { window.orderBack(nil); web.setAllMediaPlaybackSuspended(false) }

    // MARK: - YouTube's player

    /// Identifies the window's drawing, for hosting it elsewhere. nil until it has begun.
    var drawingContext: UInt32? {
        var layer = web.layer
        while let above = layer?.superlayer { layer = above }
        let selector = NSSelectorFromString("context")
        guard let layer, layer.responds(to: selector), let context = layer.perform(selector)?.takeUnretainedValue() as? NSObject,
              context.responds(to: NSSelectorFromString("contextId")), let id = context.value(forKey: "contextId") as? UInt32, id != 0 else { return nil }
        return id
    }

    func play(_ isPlaying: Bool) { wantsToPlay = isPlaying; tellPlayer() }
    func goBackToStart() { web.evaluateJavaScript("window.atmosBegin&&atmosBegin()") }
    func showAll(_ showsAll: Bool) { if self.showsAll != showsAll { self.showsAll = showsAll; tellPlayer() } }
    private func tellPlayer() { web.evaluateJavaScript("window.atmos&&atmos(\(wantsToPlay),\(showsAll))") }

    // MARK: - Pages

    func movePointer(_ pointer: SIMD2<Float>) {
        web.evaluateJavaScript("window.__atmosPointer&&__atmosPointer(\((pointer.x + 1) / 2),\((1 - pointer.y) / 2))")
    }

    func shoot(width: CGFloat, _ done: @escaping @MainActor (CGImage?) -> Void) {
        let settings = WKSnapshotConfiguration()
        settings.afterScreenUpdates = false
        settings.snapshotWidth = NSNumber(value: Double(max(width.rounded(), 1)))
        web.takeSnapshot(with: settings) { image, _ in done(image?.cgImage(forProposedRect: nil, context: nil, hints: nil)) }
    }

    // MARK: - What pages may do

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let scheme = action.request.url?.scheme else { return .cancel }
        return ["https", "about", "blob", "data", PageFiles.scheme].contains(scheme) ? .allow : .cancel
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame, let status = (response.response as? HTTPURLResponse)?.statusCode, status >= 400 { MediaStatus.post("The page answered with error \(status).", about: reference) }
        return response.canShowMIMEType ? .allow : .cancel  // Never downloads.
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        attempts = 0
        if YouTubeVideo(reference.place) == nil { MediaStatus.post(nil, about: reference) } else { tellPlayer() }
        if let properties = page.flatMap({ WallpaperEngineProject(folder: $0.folder) })?.properties {
            web.evaluateJavaScript("window.wallpaperPropertyListener&&wallpaperPropertyListener.applyUserProperties&&wallpaperPropertyListener.applyUserProperties(\(properties))")
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { tryAgain(error.localizedDescription) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { tryAgain(error.localizedDescription) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { tryAgain("The page stopped working.") }

    /// Soon at first, such as after waking before Wi-Fi is back, then every five minutes.
    private func tryAgain(_ reason: String) {
        MediaStatus.post("\(reason) Atmos will keep trying.", about: reference)
        attempts += 1
        retry?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.load() } }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + min(pow(2, Double(attempts)) * 2, 300), execute: work)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let text = message.body as? String, YouTubeVideo(reference.place) != nil else { return }
        onPlayer?(text)
        guard text == "playing" || text.hasPrefix("error") else { return }
        switch text {
        case "playing": MediaStatus.post(nil, about: reference)
        case "error 100": MediaStatus.post("This video was removed or is private.", about: reference)
        case "error 101", "error 150": MediaStatus.post("The owner of this video only allows it to play on YouTube itself.", about: reference)
        default: MediaStatus.post("YouTube couldn't play this video.", about: reference)
        }
    }

    /// Lets pages follow the pointer, and gives Wallpaper Engine pages the functions they expect. Atmos never listens to audio.
    private static let helpers = """
    window.__atmosPointer=(x,y)=>{const o={clientX:x*innerWidth,clientY:y*innerHeight,screenX:x*innerWidth,screenY:y*innerHeight,bubbles:true,cancelable:true,view:window};
      const t=document.elementFromPoint(o.clientX,o.clientY)||document;t.dispatchEvent(new PointerEvent('pointermove',o));t.dispatchEvent(new MouseEvent('mousemove',o))};
    window.wallpaperRegisterAudioListener=f=>{const quiet=new Array(128).fill(0);setInterval(()=>f(quiet),100)};
    window.wallpaperRegisterMediaStatusListener=window.wallpaperRegisterMediaPropertiesListener=window.wallpaperRegisterMediaThumbnailListener=
    window.wallpaperRegisterMediaPlaybackListener=window.wallpaperRegisterMediaTimelineListener=()=>{};
    """

    /// YouTube's own embedded player and nothing else. It starts again if something other than Atmos pauses it, and goes back to the
    /// start just before the end, where YouTube would show other videos. Loading sometimes gets stuck, and asking again helps. Filling the screen, it reaches a little past every edge: YouTube
    /// keeps a thin progress line along the lower one.
    private static func player(_ clip: PlayerClip, from first: Int) -> String {
        """
        <!DOCTYPE html><meta charset="utf-8"><meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}iframe{position:absolute;left:50%;top:50%;transform:translate(-50%,-50%);border:0;
        pointer-events:none;width:max(102vw,181.34vh);height:max(102vh,57.38vw)}.all iframe{width:min(100vw,177.78vh);height:min(100vh,56.25vw)}</style><div id="player"></div>
        <script>
        const say=m=>webkit.messageHandlers.atmos.postMessage(m);let player,wanted=true,turning=false;const start=\(clip.start),end=\(clip.end ?? 0);
        for(const e of ['keydown','keyup','keypress'])addEventListener(e,k=>{k.preventDefault();k.stopImmediatePropagation()},true);
        const begin=()=>{turning=false;player.seekTo(start<player.getDuration()-1?start:0,true)};window.atmosBegin=begin;
        const follow=()=>{if(!player||!player.getPlayerState)return;const s=player.getPlayerState();if(wanted&&s===0)begin();if(wanted&&(s===0||s===2||s===5))player.playVideo();
          if(!wanted&&(s===1||s===3))player.pauseVideo()};
        const turn=()=>{if(!player||!player.getPlayerState||player.getPlayerState()!==1)return;const length=player.getDuration(),data=player.getVideoData&&player.getVideoData();
          const stop=end&&(end<length||!length)?end:data&&data.isLive?0:length;const left=stop-player.getCurrentTime();
          if(stop>2&&left<=.15)begin();else if(stop>2&&left<=1&&!turning){turning=true;say('turn')}};
        window.atmos=(play,all)=>{wanted=play;document.body.classList.toggle('all',all);follow()};
        function onYouTubeIframeAPIReady(){player=new YT.Player('player',{host:'https://www.youtube-nocookie.com',videoId:'\(clip.video.id)',
          playerVars:{autoplay:1,mute:1,controls:0,disablekb:1,fs:0,playsinline:1,rel:0,iv_load_policy:3,start:\(first)},
          events:{onReady:e=>{say('state ready');e.target.mute();e.target.playVideo()},onStateChange:e=>{say(e.data===1?'playing':'state '+e.data);setTimeout(follow,300)},onError:e=>say('error '+e.data)}})}
        let stuck=0;setInterval(()=>{follow();if(!player||!player.getPlayerState)return;stuck=wanted&&player.getPlayerState()===3?stuck+1:0;
          if(stuck===3||stuck===6){say('state stuck');player.seekTo(Math.max(player.getCurrentTime(),\(first)),true);player.playVideo()}},3000);setInterval(turn,100);
        setInterval(()=>{if(player&&player.getPlayerState&&player.getPlayerState()===1)say('at '+Math.floor(player.getCurrentTime()))},3000);
        </script><script src="https://www.youtube.com/iframe_api"></script>
        """
    }
}

private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { target?.userContentController(controller, didReceive: message) }
}

/// Serves one imported page's folder to the web view, and nothing outside it.
final class PageFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "atmos-page"
    let folder: URL
    init(folder: URL) { self.folder = folder.standardizedFileURL.resolvingSymlinksInPath() }

    func address(of path: String) -> URL {
        var parts = URLComponents()
        parts.scheme = Self.scheme; parts.host = "page"; parts.path = "/" + path
        return parts.url!
    }

    /// nil for anything outside the folder, including through links.
    func file(for address: URL) -> URL? {
        let file = folder.appending(path: address.path(percentEncoded: false)).standardizedFileURL.resolvingSymlinksInPath()
        return file.path.hasPrefix(folder.path + "/") ? file : nil
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let address = task.request.url, let file = file(for: address), let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        var headers = ["Content-Type": type, "Access-Control-Allow-Origin": "*", "Accept-Ranges": "bytes"], body = data, status = 200
        // Videos ask for one stretch at a time.
        if let range = task.request.value(forHTTPHeaderField: "Range")?.firstMatch(of: /bytes=(\d+)-(\d*)/), let from = Int(range.1), from < data.count {
            let to = min(Int(range.2) ?? data.count - 1, data.count - 1)
            if to >= from { body = data.subdata(in: from..<(to + 1)); status = 206; headers["Content-Range"] = "bytes \(from)-\(to)/\(data.count)" }
        }
        headers["Content-Length"] = "\(body.count)"
        task.didReceive(HTTPURLResponse(url: address, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(body)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// A window that never takes the keyboard.
private final class DeafWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
