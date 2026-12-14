import AVFoundation
import CoreLocation
import CoreImage
import QuartzCore
import UIKit

extension CameraController {
    // MARK: - Recording

    func setVideoHeight(_ lines: Int) {
        sessionQueue.async { [weak self] in
            guard let self, self.videoHeight != lines, !self.isRecording else { return }
            DispatchQueue.main.async { self.videoHeight = lines }
            self.videoHeight = lines
            guard self.isVideoMode else { return }
            self.rebuildSession()
            self.applyStabilisation()
        }
    }

    func setVideoFrameRate(_ fps: Int) {
        sessionQueue.async { [weak self] in
            guard let self, self.videoFrameRate != fps, !self.isRecording else { return }
            DispatchQueue.main.async { self.videoFrameRate = fps }
            self.videoFrameRate = fps
            guard self.isVideoMode else { return }
            self.rebuildSession()
            self.applyStabilisation()
        }
    }

    /// Switches between normal speed, slow motion and time-lapse.
    ///
    /// Slow motion takes the fastest rate the camera offers at 1080p - 240 on
    /// this phone, 120 otherwise - because the slowing is the ratio of that rate
    /// to the thirty a second it is played at. Leaving it puts the rate back.
    func setVideoSpeed(_ speed: VideoSpeed) {
        sessionQueue.async { [weak self] in
            guard let self, self.videoSpeed != speed, !self.isRecording else { return }
            let leavingSlow = self.videoSpeed == .slowMotion
            self.videoSpeed = speed
            DispatchQueue.main.async { self.videoSpeed = speed }
            Diagnostics.log("video: speed \(speed.rawValue)")

            if speed == .slowMotion {
                self.frameRateBeforeSlowMotion = self.videoFrameRate
                self.videoHeight = 1080
                self.videoFrameRate = self.slowCaptureRate
                DispatchQueue.main.async { self.videoHeight = 1080 }
            } else if leavingSlow {
                self.videoFrameRate = min(self.frameRateBeforeSlowMotion, 60)
            }
            if speed == .timeLapse { self.videoFrameRate = 30 }
            DispatchQueue.main.async { self.videoFrameRate = self.videoFrameRate }
            guard self.isVideoMode else { return }
            // `selectVideoFormat` falls back to the nearest rate on offer, which
            // is 120 where 240 does not exist.
            self.rebuildSession()
            self.applyStabilisation()
        }
    }

    /// Played back at thirty frames a second, or twenty-five when the
    /// anti-flicker setting films at multiples of 25 for 50 Hz light.
    var slowPlaybackRate: Int { SettingsStore.antiFlickerHz == 50 ? 25 : 30 }

    /// Filmed at the playback rate times the slowing: 4x is 120 fps (100 for
    /// 50 Hz), 8x is 240 (200). 240 is the camera's ceiling.
    var slowCaptureRate: Int { min(slowPlaybackRate * slowFactor, 240) }

    /// Auto, Apple's way: frames kept every half second while filming, then the
    /// clip sped up by doubling until it plays in forty seconds or less.
    var isAutoLapse: Bool { timeLapseInterval <= 0 }
    var effectiveLapseInterval: Double { isAutoLapse ? 0.5 : timeLapseInterval }

    /// Two, four or eight times slower.
    func setSlowFactor(_ factor: Int) {
        UserDefaults.standard.set(factor, forKey: SettingsStore.slowFactorKey)
        sessionQueue.async { [weak self] in
            guard let self, self.slowFactor != factor, !self.isRecording else { return }
            self.slowFactor = factor
            DispatchQueue.main.async { self.slowFactor = factor }
            guard self.isVideoMode, self.videoSpeed == .slowMotion else { return }
            self.videoFrameRate = self.slowCaptureRate
            DispatchQueue.main.async { self.videoFrameRate = self.videoFrameRate }
            Diagnostics.log("video: slow motion \(factor)x, filming at \(self.videoFrameRate) fps")
            self.rebuildSession()
            self.applyStabilisation()
        }
    }

    /// The time a frame filmed at `time` takes in the clip, or nil when a
    /// time-lapse leaves it out.
    func recordedTime(for time: CMTime) -> CMTime? {
        guard let origin = speedOrigin else { return time }
        switch videoSpeed {
        case .normal:
            return time
        case .slowMotion:
            // Recorded in real time; `SlowMotionRenderer` slows it after the take.
            return time
        case .timeLapse:
            if let last = lastKeptTime,
               CMTimeGetSeconds(CMTimeSubtract(time, last)) < effectiveLapseInterval - 0.005 {
                return nil
            }
            lastKeptTime = time
            defer { keptFrames += 1 }
            return CMTimeAdd(origin, CMTime(value: CMTimeValue(keptFrames), timescale: 30))
        }
    }

    func startRecording() {
        sessionQueue.async { [weak self] in
            // A time-lapse keeps metering: it runs long enough for the light to
            // change, and an exposure fixed at the start of a sunset would be a
            // black clip by the end of it.
            guard let self, self.videoSpeed != .timeLapse else { return }
            self.freezeExposureForRecording(true)
        }
        videoQueue.async { [weak self] in
            guard let self, !self.isRecording else { return }
            self.wantsRecordingStart = true
        }
    }

    /// Stops the meter and the white balance from moving mid-shot.
    ///
    /// This is the difference between footage and home video, and it is the one
    /// thing every professional video app does that a photo app does not. A meter
    /// that is still working during a take rides the exposure whenever someone walks
    /// through frame or the camera pans past a window - a slow brightness pump that
    /// nobody notices while filming and nobody can remove afterwards. White balance
    /// does the same to colour, and on a graded image it is worse: the look is
    /// applied on top of a base that is quietly sliding underneath it.
    ///
    /// Locked at the moment of rolling rather than left to the photographer, because
    /// the failure is invisible until the footage is watched. A shot can be composed
    /// and metered freely; it simply stops changing once it is being recorded.
    func freezeExposureForRecording(_ freeze: Bool) {
        guard let device else { return }
        guard (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }

        if freeze, videoSpeed == .slowMotion, applyFlickerFreeExposure(on: device) {
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
        } else if freeze {
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            Diagnostics.log(String(format: "video: locked at %.4fs ISO %.0f for the take",
                                   CMTimeGetSeconds(device.exposureDuration), device.iso))
        } else {
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        }
    }

    /// Exposes each slow-motion frame for a whole number of flicker cycles.
    ///
    /// Mains lighting pulses at twice its frequency. A 1/240 s exposure catches a
    /// different part of each pulse in each frame, and slowed eight times that is
    /// a picture breathing in brightness - the flicker seen in the first slow
    /// motion, filmed at 1/244 s under lamps. 1/100 s (1/120 s at 60 Hz) spans a
    /// whole pulse and evens it out, with the ISO raised to keep the brightness.
    ///
    /// Not applied in bright light, where the ISO it would need is below the
    /// sensor's floor: that is daylight, which does not flicker, and forcing the
    /// exposure there would only overexpose. Returns whether it was applied.
    func applyFlickerFreeExposure(on device: AVCaptureDevice) -> Bool {
        let hz = SettingsStore.antiFlickerHz
        guard hz > 0, device.isExposureModeSupported(.custom) else { return false }
        let cycle = 1.0 / Double(2 * hz)
        let frame = 1.0 / Double(videoFrameRate)
        let current = CMTimeGetSeconds(device.exposureDuration)
        guard cycle <= frame + 0.0001 else {
            Diagnostics.log(String(format:
                "video: %d fps frames are shorter than a %d Hz flicker cycle; "
                + "slow motion may flicker under lamps", videoFrameRate, hz))
            return false
        }
        let neededISO = device.iso * Float(current / cycle)
        let format = device.activeFormat
        guard neededISO >= format.minISO else {
            Diagnostics.log(String(format:
                "video: bright light (1/%.0f s at ISO %.0f), no flicker to avoid",
                1 / current, device.iso))
            return false
        }
        let iso = min(neededISO, format.maxISO)
        device.setExposureModeCustom(duration: CMTime(seconds: cycle, preferredTimescale: 1_000_000),
                                     iso: iso, completionHandler: nil)
        Diagnostics.log(String(format:
            "video: anti-flicker 1/%.0f s at ISO %.0f for the take (meter said 1/%.0f s at ISO %.0f)",
            1 / cycle, iso, 1 / current, device.iso))
        return true
    }

    func stopRecording() {
        videoQueue.async { [weak self] in
            guard let self, self.recorder.state == .recording else { return }
            self.sessionQueue.async { self.freezeExposureForRecording(false) }
            let speed = self.videoSpeed
            let filmed = Double(self.videoFrameRate)
            let playback = self.slowPlaybackRate
            let ramp = self.slowRamp
            let elapsed = self.recordedSecondsShadow
            let frames = self.framesDuringTake
            let lapse = Int((self.effectiveLapseInterval * 30).rounded())
            let auto = self.isAutoLapse
            let kept = self.keptFrames
            let factor = self.slowFactor
            Diagnostics.log(String(format:
                "video: %d frames reached the recorder in %.1f s (%.0f fps of %.0f asked)",
                frames, elapsed, elapsed > 0 ? Double(frames) / elapsed : 0, filmed))
            self.recorder.finish { url in
                DispatchQueue.main.async {
                    self.isRecording = false
                    self.recordedSeconds = 0
                    guard let url else { return }
                    Diagnostics.log("video: clip written, \(url.lastPathComponent)")
                    switch speed {
                    case .normal:
                        self.onClipRecorded?(url, ClipInfo(kind: "Video"))
                    case .timeLapse:
                        self.finishTimeLapse(url, kept: kept, lapse: lapse, auto: auto)
                    case .slowMotion:
                        self.finishSlowMotion(url, filmed: filmed, playback: playback,
                                              ramp: ramp, factor: factor)
                    }
                }
            }
        }
    }

    /// Slows the real-time recording, keeping the recording itself so the slowed
    /// part can be moved and re-timed later from the gallery.
    private func finishSlowMotion(_ url: URL, filmed: Double, playback: Int,
                                  ramp: Bool, factor: Int) {
        isRenderingSlowMotion = true
        let started = CACurrentMediaTime()
        Task {
            let asset = AVURLAsset(url: url)
            let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            let plan = ClipPlan.slowMotion(duration: duration, factor: filmed / Double(playback),
                                           ramp: ramp, playbackRate: playback)
            let target = url.deletingPathExtension().appendingPathExtension("slow.mov")
            do {
                try await ClipComposer.export(asset, plan: plan, to: target)
                Diagnostics.log(String(format:
                    "slow motion: %.1f s filmed at %.0f fps -> %.1f s at %d fps, %dx%@, rendered in %.1f s",
                    duration, filmed, plan.resultDuration, playback, factor,
                    ramp ? ", normal speed at each end" : "", CACurrentMediaTime() - started))
                await MainActor.run {
                    self.isRenderingSlowMotion = false
                    self.onClipRecorded?(target, ClipInfo(kind: "Slow motion \(factor)×",
                                                          source: url, plan: plan,
                                                          sourceRate: filmed))
                }
            } catch {
                Diagnostics.log("slow motion: could not render - \(error.localizedDescription)")
                // The real-time recording, rather than nothing.
                await MainActor.run {
                    self.isRenderingSlowMotion = false
                    self.onClipRecorded?(url, ClipInfo(kind: "Video"))
                }
            }
        }
    }

    /// An auto time-lapse longer than forty seconds is sped up by doubling until
    /// it fits - kept frames dropped evenly - as Apple's camera keeps every
    /// time-lapse between twenty and forty seconds.
    private func finishTimeLapse(_ url: URL, kept: Int, lapse: Int, auto: Bool) {
        guard auto, kept > 1200 else {
            onClipRecorded?(url, ClipInfo(kind: "Time-lapse ×\(lapse)"))
            return
        }
        let doublings = Int(ceil(log2(Double(kept) / 1200)))
        let speed = pow(2, Double(doublings))
        isRenderingSlowMotion = true
        Task {
            let asset = AVURLAsset(url: url)
            let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            let plan = ClipPlan(trimStart: 0, trimEnd: duration, slowStart: 0, slowEnd: duration,
                                factor: 1 / speed, playbackRate: 30)
            let target = url.deletingPathExtension().appendingPathExtension("auto.mov")
            do {
                try await ClipComposer.export(asset, plan: plan, to: target)
                try? FileManager.default.removeItem(at: url)
                Diagnostics.log(String(format: "time-lapse: %d frames, %.0f s -> %.0f s (x%d)",
                                       kept, duration, plan.resultDuration, lapse * Int(speed)))
                await MainActor.run {
                    self.isRenderingSlowMotion = false
                    self.onClipRecorded?(target, ClipInfo(kind: "Time-lapse ×\(lapse * Int(speed))"))
                }
            } catch {
                Diagnostics.log("time-lapse: could not shorten - \(error.localizedDescription)")
                await MainActor.run {
                    self.isRenderingSlowMotion = false
                    self.onClipRecorded?(url, ClipInfo(kind: "Time-lapse ×\(lapse)"))
                }
            }
        }
    }

    func reportFrameRate() {
        let now = CACurrentMediaTime()
        if frameRateWindowStart == 0 { frameRateWindowStart = now }
        framesInWindow += 1

        let elapsed = now - frameRateWindowStart
        guard elapsed >= 5 else { return }

        // Reported with the exposure, because the two are not independent: a frame
        // exposed for a fifteenth of a second cannot arrive more than fifteen times
        // a second, whatever the pipeline does. Without this the rate reads as
        // slowness when it may only be darkness.
        let duration = device.map { CMTimeGetSeconds($0.exposureDuration) } ?? 0
        let ceiling = duration > 0 ? 1 / duration : 0
        // The dropped count is the number that actually answers the question of
        // smoothness. Frames per second here counts frames *arriving*; if the main
        // thread cannot keep up, they arrive on time and are thrown away, and the
        // rate reads healthy while the picture stutters. A figure near zero means
        // any slowness is the camera's, not ours.
        let dropped = coalescedLock.withLock { defer { coalescedInWindow = 0 }; return coalescedInWindow }
        // Thermal state, because the viewfinder was seen collapsing to 1.3 fps
        // after a ten-second stack while the exposure would have allowed sixty -
        // so the light was not the limit. Whether that is heat or something of
        // ours is exactly the sort of question that gets guessed at for hours and
        // answered in one word.
        let heat: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: heat = "cool"
        case .fair: heat = "warm"
        case .serious: heat = "HOT"
        case .critical: heat = "CRITICAL"
        @unknown default: heat = "?"
        }
        Diagnostics.log(String(format:
            "viewfinder: %.1f fps | exposure %.4fs allows %.0f fps | %d dropped waiting on main"
            + " | %@",
            Double(framesInWindow) / elapsed, duration, ceiling, dropped, heat))
        frameRateWindowStart = now
        framesInWindow = 0
    }

    /// Sampled every twelfth frame: this is a GPU-to-CPU readback like the
    /// histogram, and one reading a second is plenty for a number that only gets
    /// read when the shutter fires.
    func updatePreviewMean(from image: CIImage) {
        framesSincePreviewMean += 1
        guard framesSincePreviewMean >= 30 else { return }
        framesSincePreviewMean = 0

        // Once a second, and no longer behind the diagnostics switch.
        //
        // It was gated because it cost two GPU-to-CPU readbacks twice a second on
        // the context that draws the viewfinder. That reason expired when the
        // offscreen context was split off: these now run there, at low priority,
        // where they cannot take the display's turn.
        //
        // Turning it on matters because of what it feeds. The preview arrives from
        // the ISP already tone-mapped while the still is developed from raw, so the
        // look sits on a different base in each - the mismatch this app exists to
        // not have. Fixing it needs the transform between the two measured, and the
        // measurement was switched off, so it was never gathered during ordinary
        // use. Now every photograph contributes a reading.
        guard let spread = pipeline.tonalSpread(of: image) else {
            // Said out loud. A measurement that fails quietly is worse than no
            // measurement: the last time one did in this project, the absent number
            // was read as a finding for two rounds before anyone checked whether it
            // had been taken at all.
            if !warnedAboutPreviewSpread {
                warnedAboutPreviewSpread = true
                Diagnostics.log("match: tonalSpread of the preview returned nothing, "
                                + "extent \(image.extent)")
            }
            return
        }
        lastPreviewMean = spread.mean
        lastPreviewSpread = spread.deviation
    }

    /// Measured on the graded image rather than the raw frame: what matters is
    /// whether the picture being *made* is clipping, not whether the sensor was.
    /// Keeps the look picker supplied with something to draw on.
    ///
    /// Two things here were wrong and both were invisible. The frame kept was
    /// `processed` - the picture with the *current* look already in it - so every
    /// card showed that look compounded with the one it was advertising, which is
    /// why they read as variations on each other rather than as eight choices. The
    /// base has to be the frame before the pipeline touches it.
    ///
    /// And it was kept always, panel open or not, which pinned a capture buffer for
    /// the life of the app to feed a view that is usually closed.
    func updateLookCardFrame(from image: CIImage) {
        guard wantsLookCards else { return }

        framesSinceLookCard += 1
        guard framesSinceLookCard >= 12 else { return }
        framesSinceLookCard = 0

        if let detached = pipeline.detachedFrame(from: image) {
            lastPreviewFrame = detached
        }
    }

    func updateHistogram(from image: CIImage) {
        guard showsHistogram else {
            if histogram != nil { DispatchQueue.main.async { self.histogram = nil } }
            return
        }
        framesSinceHistogram += 1
        guard framesSinceHistogram >= 10 else { return }
        framesSinceHistogram = 0

        // Every tenth frame rather than every sixth. This is a synchronous readback
        // on the video queue, so each one delays the frame it runs on; at fifteen
        // frames a second the old rate was stalling the stream twice a second to
        // redraw bars that had barely moved.
        let data = pipeline.histogram(of: image)
        DispatchQueue.main.async { self.histogram = data }
    }

    /// Viewfinder aids, layered onto the preview and nowhere else. Kept in one
    /// place so there is exactly one path a file could accidentally take through
    /// them - and it does not.
    func decorate(_ image: CIImage) -> CIImage {
        var shown = image
        if showsPeaking { shown = pipeline.applyPeaking(shown) }
        if showsZebras { shown = pipeline.applyZebras(shown) }
        return shown
    }

    /// Hands focus back to the camera.
    func resetFocusToAuto() {
        withDevice { device in
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
        }
    }

    /// Focuses and meters where the frame was touched.
    ///
    /// In Auto the camera keeps focusing on that spot, and lets it go once the
    /// scene changes; in Lock it focuses once and holds that distance.
    func focus(at point: CGPoint) {
        let mode = focusMode
        withDevice { device in
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = point
                if mode == .auto, device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                } else if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            }
            device.isSubjectAreaChangeMonitoringEnabled = mode == .auto
        }
    }

    /// The whole frame again: focus and exposure from the centre, continuous.
    func resetFocusToCentre() {
        withDevice { device in
            let centre = CGPoint(x: 0.5, y: 0.5)
            if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = centre }
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = centre }
            if device.isExposureModeSupported(.continuousAutoExposure),
               device.exposureMode != .custom {
                device.exposureMode = .continuousAutoExposure
            }
            device.isSubjectAreaChangeMonitoringEnabled = false
        }
    }

    /// Exposure compensation, in stops.
    ///
    /// This shifts what the meter aims for rather than fixing the exposure
    /// outright, which is why it is the control reached for most often: the camera
    /// keeps adapting to the scene, just to a target you moved.
    func setExposureBias(_ stops: Float) {
        withDevice { device in
            let clamped = min(max(stops, device.minExposureTargetBias),
                              device.maxExposureTargetBias)
            device.setExposureTargetBias(clamped, completionHandler: nil)
        }
    }

    /// Continuous zoom, for the pinch gesture. No detents, no haptics: this runs
    /// many times a second while a finger moves.
    func setContinuousZoom(_ multiplier: CGFloat) {
        withDevice { [weak self] device in
            guard let self else { return }
            let raw = min(max(multiplier * self.zoomBase, device.minAvailableVideoZoomFactor),
                          device.maxAvailableVideoZoomFactor)
            device.videoZoomFactor = raw
            let ui = raw / self.zoomBase
            DispatchQueue.main.async { self.currentZoom = ui }
        }
    }

    /// Selects a lens by its photographer-facing multiplier.
    func setZoom(_ multiplier: CGFloat) {
        withDevice { [weak self] device in
            guard let self else { return }
            let raw = min(max(multiplier * self.zoomBase, device.minAvailableVideoZoomFactor),
                          device.maxAvailableVideoZoomFactor)
            device.videoZoomFactor = raw
            DispatchQueue.main.async { self.currentZoom = multiplier }
        }
    }

}
