import AVFoundation
import CoreLocation
import CoreImage
import QuartzCore
import UIKit

extension CameraController {
    // MARK: - Long exposure

    /// Starts a stacked exposure.
    ///
    /// Exposure is locked for the duration: letting the ISP keep metering while
    /// frames accumulate would make the average drift in brightness, which shows
    /// up as banding across the stack rather than as a cleanly exposed frame.
    func beginLongExposure(seconds: Double, aligning: Bool = false,
                           shake: Double = 0, shakePeak: Double = 0) {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning, seconds > 0 else { return }

            guard let device = self.device else {
                Diagnostics.log("night: no device open")
                return
            }
            do {
                try device.lockForConfiguration()
                if aligning {
                    self.applyNightBias(to: device, shake: shake, peak: shakePeak)
                } else {
                    self.openTheShutterWide(on: device)
                }
                device.unlockForConfiguration()
            } catch {
                Diagnostics.log("night: could not lock the device - \(error.localizedDescription)")
            }

            // The stack waits for the meter, so its first frames are already bright.
            self.lockAfterMeteringSettles()

            let accumulator = LongExposureAccumulator(
                context: self.pipeline.ciContext,
                colorSpace: RenderPipeline.workingColorSpace,
                alignsFrames: aligning)

            self.videoQueue.async {
                self.longExposureDuration = seconds
                self.longExposureStart = CACurrentMediaTime()
                self.activeAccumulator = accumulator
            }
            DispatchQueue.main.async { self.isCapturing = true }
        }
    }

    /// Gathers more light per frame, which is the half of night mode that averaging
    /// cannot supply.
    ///
    /// Averaging N frames divides noise by the square root of N and leaves exposure
    /// exactly where it was. Stacking the short, dark frames a meter picks in a dark
    /// room therefore yields a photograph just as dark and merely cleaner.
    ///
    /// The obvious way to fix that - `setExposureModeCustom`, naming a duration and
    /// an ISO outright - is **not available here**. The triple camera reports
    /// `isExposureModeSupported(.custom)` as false: it is a virtual device switching
    /// between three physical lenses, and a fixed exposure has no meaning across
    /// that. So the light is asked for indirectly, by moving the meter's target and
    /// letting the ISP decide how to reach it. Less control, but it is control the
    /// hardware will actually accept.
    func applyNightBias(to device: AVCaptureDevice, shake: Double, peak: Double) {
        let headroom = device.maxExposureTargetBias
        guard headroom > 0.1 else {
            Diagnostics.log("night: no exposure bias headroom on this device")
            return
        }

        savedBias = device.exposureTargetBias
        let target = min(savedBias + 2.0, headroom)
        Diagnostics.log(String(format: "night: bias %.2f -> %+.2f EV (max %+.2f)",
                               savedBias, target, headroom))
        device.setExposureTargetBias(target, completionHandler: nil)

        capExposureDuration(on: device, shake: shake, peak: peak)
    }

    /// Caps how long any one frame may stay open, and then asks for frames exactly
    /// that fast.
    ///
    /// This method used to do the opposite, and the reasoning behind it was half
    /// right. Two extra stops of exposure bias were being answered entirely with
    /// sensitivity - ISO at the ceiling, duration pinned at 1/15s - so the frame
    /// rate was capped to five a second to free the duration up. It worked: frames
    /// then stayed open a fifth of a second and arrived bright.
    ///
    /// A fifth of a second is also some six stops past what a hand holds still. The
    /// resulting blur is *inside each frame*, where registration cannot reach it -
    /// aligning frames corrects where a frame sits, never what moved while it was
    /// being taken. The stack was carefully lining up smears.
    ///
    /// Two quantities were being confused. **Blur is set by the per-frame duration;
    /// noise is set by the total time gathered.** The frame rate was the only lever
    /// being pulled, so the two were welded together at a fifth of a second.
    /// Separating them costs nothing: fifteen frames of 200ms is three seconds of
    /// open shutter, and ninety frames of 33ms is 2.97 seconds of open shutter. The
    /// same photons, one sixth of the smear - and averaging divides noise by the
    /// square root of the count, which just went up six-fold.
    ///
    /// That is what a night mode is, and why a phone asks you to hold still for
    /// three seconds without ever opening the shutter for three seconds.
    func capExposureDuration(on device: AVCaptureDevice, shake: Double, peak: Double) {
        // How far the scene sweeps per pixel of the working image. The wide lens
        // covers roughly 1.2 radians across about 1600 working pixels; zooming in
        // narrows the field without adding pixels, so each pixel subtends less and
        // the same tremor smears proportionally further.
        let radiansPerPixel = 7.5e-4 / Double(max(currentZoom, 1))

        // Three pixels of smear at the working size, which is about one and a half
        // in the picture as shown.
        //
        // Two was costing more than it bought. At the ceiling of ISO 12096 the last
        // night shots still needed lifting by 1.5x and 2.9x afterwards, which says
        // plainly that light, not sharpness, is what these frames are short of.
        let tolerance = 3 * radiansPerPixel

        // A floor under the motion, because a reading of exactly zero means the
        // sensor has not been consulted rather than that the hand is perfectly
        // still, and dividing by it would ask for an exposure of minutes.
        let motion = max(shake, 0.012)

        let format = device.activeFormat

        // The knee, and the thing the first version of this method missed.
        //
        // Frames cannot be asked for faster than the format will produce them, and
        // this one stops at thirty a second. So above a thirtieth of a second,
        // shortening the exposure is free - fewer photons per frame, proportionally
        // more frames, same total. Below it, there are no more frames to be had:
        // the sensor simply sits idle between them and the light is *gone*.
        //
        // It measured 20% duty on the last night shot - three seconds of holding
        // still to collect 0.59 seconds of light. Halving the exposure past this
        // point buys sharpness at one-for-one in light with nothing to offset it,
        // and a slightly soft photograph beats a clean-edged noisy one.
        let fastest = format.videoSupportedFrameRateRanges
            .map(\.minFrameDuration)
            .min(by: { CMTimeCompare($0, $1) < 0 })
            ?? CMTime(value: 1, timescale: 30)
        let knee = CMTimeGetSeconds(fastest)

        // Half the frame period is as far below the knee as this will go: some
        // blur, rather than a quarter of the light.
        var wanted = min(1.0 / 8, max(knee / 2, tolerance / motion))

        // And if the answer lands just under the knee, take the knee.
        //
        // Duty came out at 50-55% on the last two night shots: half of the three
        // seconds the photographer spent holding still collected nothing at all,
        // because a 17ms ceiling under a 33ms frame period leaves the sensor idle
        // between frames. Rounding up to the period doubles the light for a third
        // more smear, and at ISO 12096 with a 2.9x lift still to come, that is not
        // a close call.
        if wanted >= knee / 1.6 { wanted = knee }

        let shortest = CMTimeGetSeconds(format.minExposureDuration)
        let longest = CMTimeGetSeconds(format.maxExposureDuration)
        let seconds = min(max(wanted, shortest), longest)
        let cap = CMTime(seconds: seconds, preferredTimescale: 1_000_000)

        savedMaxExposureDuration = device.activeMaxExposureDuration
        device.activeMaxExposureDuration = cap

        // setExposureModeCustom is unavailable on this virtual device - measured,
        // not assumed - but a ceiling is not the same request: it constrains the
        // meter rather than replacing it, and the meter stays in charge. Read back
        // rather than reported, because the two have differed before on this phone.
        Diagnostics.log(String(format:
            "night: shake %.3f (worst quarter %.3f) rad/s at %.1fx -> cap %.4fs "
            + "(asked %.4fs, format %.4fs..%.4fs)",
            shake, peak, Double(currentZoom),
            CMTimeGetSeconds(device.activeMaxExposureDuration),
            seconds, shortest, longest))

        // And now ask for frames exactly as fast as that ceiling permits.
        let period = CMTimeCompare(cap, fastest) > 0 ? cap : fastest

        savedMinFrameDuration = device.activeVideoMinFrameDuration
        savedMaxFrameDuration = device.activeVideoMaxFrameDuration
        device.activeVideoMinFrameDuration = period
        device.activeVideoMaxFrameDuration = period

        // Duty is the number that says whether any of this is working. It is the
        // fraction of the time the photographer holds still that the shutter is
        // actually open, and it was the quantity nobody was looking at while the
        // exposure ceiling was being tightened.
        // From the ceiling, which is what was granted rather than what gets used.
        // The meter chose half of it on the last handheld shot and the line still
        // read 100%, which is a diagnostic telling a comfortable story. The real
        // figure is reported at the end of the stack, from the exposure actually
        // taken.
        let duty = seconds / CMTimeGetSeconds(period)
        Diagnostics.log(String(format:
            "night: frame pacing -> %.4fs (%.0f fps), ceiling allows duty %.0f%%, "
            + "up to %.2fs of light per second held",
            CMTimeGetSeconds(period), 1 / CMTimeGetSeconds(period), duty * 100, duty))
    }
    /// Lets each frame stay open as long as the sensor allows, for a stack that
    /// is not being held in a hand.
    ///
    /// This is the mirror image of `capExposureDuration`, and its absence was a
    /// plain defect rather than a subtlety. A long exposure kept whatever the meter
    /// had settled on and averaged two hundred and forty frames of a thirtieth of a
    /// second - and **averaging does not brighten anything**. The mean of frames
    /// exposed correctly is a frame exposed correctly, so an eight-second exposure
    /// came out at exactly viewfinder brightness. It smoothed motion, which is half
    /// of what a long exposure is for, and delivered none of the light, which is
    /// the other half.
    ///
    /// Night mode shortens each frame because a hand shakes. On a tripod nothing
    /// shakes, so the constraint inverts: open each frame as wide as the format
    /// permits - a full second here - and pace the stream to match, so eight
    /// seconds is eight frames of a second each rather than two hundred and forty
    /// of a thirtieth. Thirty times the light per frame, and the average carries it.
    ///
    /// A bright scene is unharmed: this is a ceiling, not an instruction, and the
    /// meter still chooses. It simply now *has* the room it never had.
    func openTheShutterWide(on device: AVCaptureDevice) {
        let format = device.activeFormat
        let longest = min(1.0, CMTimeGetSeconds(format.maxExposureDuration))
        guard longest > 0 else { return }

        let cap = CMTime(seconds: longest, preferredTimescale: 1_000_000)
        savedMaxExposureDuration = device.activeMaxExposureDuration
        device.activeMaxExposureDuration = cap

        // Two stops, as night mode asks for. Without headroom in the target the
        // meter has no reason to reach for the duration now available to it.
        let headroom = device.maxExposureTargetBias
        if headroom > 0.1 {
            savedBias = device.exposureTargetBias
            device.setExposureTargetBias(min(savedBias + 2.0, headroom), completionHandler: nil)
        }

        savedMinFrameDuration = device.activeVideoMinFrameDuration
        savedMaxFrameDuration = device.activeVideoMaxFrameDuration
        device.activeVideoMinFrameDuration = cap
        device.activeVideoMaxFrameDuration = cap

        Diagnostics.log(String(format:
            "long: per-frame ceiling %.3fs (format allows %.3fs), pacing %.3fs",
            CMTimeGetSeconds(device.activeMaxExposureDuration),
            CMTimeGetSeconds(format.maxExposureDuration), longest))
    }

    /// Freezes the meter once it has settled at the brighter target.
    ///
    /// Both halves matter and they are separated in time on purpose. Locking
    /// immediately would freeze the *old*, dark reading before the ISP has
    /// responded to the new target; never locking at all would let the meter drift
    /// across the seconds of the stack, and a stack of frames at differing
    /// brightness averages into banding rather than into a photograph.
    func lockAfterMeteringSettles() {
        // Long enough for the meter to have seen several frames *at the pacing just
        // set*, which is not a constant.
        //
        // A fixed third of a second was right while night mode ran at thirty frames
        // a second. It then froze the tripod path solid: that path asks for one
        // frame a second, so locking after 0.35s locked in a reading taken before a
        // single frame had arrived under the new terms. The measured result was an
        // eight-second exposure metered at 1/30s with a one-second ceiling sitting
        // unused above it - the ceiling was granted and the meter never looked up.
        let period = device.map { CMTimeGetSeconds($0.activeVideoMinFrameDuration) } ?? 0
        let delay = max(0.35, min(3.5, period * 3))
        Diagnostics.log(String(format: "exposure: settling for %.2fs (frame period %.3fs)",
                               delay, period))
        sessionQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let device = self.device else { return }
            guard (try? device.lockForConfiguration()) != nil else { return }
            if device.isExposureModeSupported(.locked) {
                device.exposureMode = .locked
                Diagnostics.log(String(format: "night: metered %.4fs ISO %.0f, locked",
                                       CMTimeGetSeconds(device.exposureDuration), device.iso))
            }
            device.unlockForConfiguration()
        }
    }

    /// Called on the video queue once the requested duration has elapsed.
    func finishLongExposure() {
        guard let accumulator = activeAccumulator, let averaged = accumulator.image else {
            activeAccumulator = nil
            return
        }
        activeAccumulator = nil

        // Reported against what the gyroscope predicted, because the two have
        // already disagreed once and the disagreement is the useful part. Drift is
        // doubled from the mean because a shift measured against a fixed reference
        // grows through the stack: the mean is about half the final.
        let exposed = device.map { CMTimeGetSeconds($0.exposureDuration) } ?? 0
        let drift = longExposureDuration > 0
            ? 2 * Double(accumulator.meanShift) / longExposureDuration : 0
        Diagnostics.log(String(format:
            "stack: %d frames over %.1fs, %d aligned, %d rejected, "
            + "%.2fs of light gathered (%.0f%% duty), last frame %.4fs ISO %.0f | "
            + "measured drift %.1f px/s = %.2f px of smear per frame",
            accumulator.frameCount, longExposureDuration, accumulator.alignedCount,
            accumulator.rejectedCount,
            Double(accumulator.frameCount) * exposed,
            100 * Double(accumulator.frameCount) * exposed / max(longExposureDuration, 0.001),
            exposed, Double(device?.iso ?? 0), drift, drift * exposed))

        // Sampled once. Reading the provider twice - once to render, once to file
        // the result - lets a slider moved in between put a frame under settings it
        // was not made with, which is the same defect the still path had.
        let captured = settingsProvider()

        // Lifted before anything else touches it: the look, the black point and the
        // grain all expect a frame at a sensible brightness, and grading a nearly
        // black image and then brightening the result would amplify the grading.
        // Lifted whichever kind of stack this was. The lift was reserved for night
        // mode on the reasoning that a tripod exposure keeps what the meter chose -
        // but that reasoning is what left an eight-second exposure no brighter than
        // the viewfinder. It is adaptive, so a scene already at a sensible
        // brightness passes through untouched and says so in the log.
        let lifted = pipeline.liftStackedFrame(averaged)

        // The average came off the preview stream, which the ISP already
        // tone-mapped, so it takes the preview path rather than the RAW one.
        let pair = pipeline.processPair(lifted, source: .cameraPreview,
                                        settings: captured)
        let still = StillResult(rawData: nil,
                                neutral: pair.neutral,
                                looked: pair.looked,
                                metadata: [:],
                                disparity: nil,
                                settings: captured)

        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            if (try? device.lockForConfiguration()) != nil {
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                // The night boost was borrowed, not adopted.
                device.setExposureTargetBias(self.savedBias, completionHandler: nil)
                if let min = self.savedMinFrameDuration { device.activeVideoMinFrameDuration = min }
                if let max = self.savedMaxFrameDuration { device.activeVideoMaxFrameDuration = max }
                if let cap = self.savedMaxExposureDuration { device.activeMaxExposureDuration = cap }
                self.savedMinFrameDuration = nil
                self.savedMaxFrameDuration = nil
                self.savedMaxExposureDuration = nil
                device.unlockForConfiguration()
            }
        }

        DispatchQueue.main.async {
            self.isCapturing = false
            self.longExposureProgress = 0
            self.onStillCaptured?(still)
        }
    }

    // MARK: - Capture

    // MARK: - Stacked stills

    /// A long exposure taken as full-resolution frames rather than viewfinder ones.
    ///
    /// The previous implementation averaged the preview stream and could not have
    /// worked: 1200x1600 tone-mapped pixels, about four percent of an ordinary shot
    /// from this app, and averaging correctly exposed frames yields a correctly
    /// exposed frame rather than a brighter one. An eight-second exposure came out
    /// at exactly viewfinder brightness, which is what was reported and what the
    /// code did.
    ///
    /// Here the meter is consulted once and then overruled. It is asked what it
    /// would choose - a thirtieth of a second at ISO 1638, in the scene this was
    /// measured in - and the same exposure is restated as the longest frame the
    /// sensor allows: one second at ISO 55. Same brightness by construction, thirty
    /// times less amplification, and eight of those averaged for the noise.
    func captureStackedStill(seconds: Double, handheldShake: Double? = nil) {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            DispatchQueue.main.async { self.isCapturing = true }

            // Only the bare wide angle takes an order. The triple camera is three
            // lenses behind one input, where a fixed exposure has no meaning, and
            // it says so - measured, both ways round.
            if !(self.device?.isExposureModeSupported(.custom) ?? false) {
                Diagnostics.log("stack: swapping to the wide angle for a commanded exposure")
                self.forcesWideAngle = true
                self.rebuildSession()
            }

            // The meter has to see the new device before it can be asked anything.
            self.sessionQueue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self else { return }
                self.stackMetadata = [:]
                self.stackLocation = self.locationProvider?()
                let accumulator = StackedStillAccumulator(
                    context: self.pipeline.ciContext,
                    colorSpace: RenderPipeline.workingColorSpace)
                self.fireBracket(seconds: seconds, into: accumulator, soFar: 0,
                                 handheldShake: handheldShake)
            }
        }
    }

    /// One bracket, repeated until the requested duration has been gathered.
    ///
    /// `maxBracketedCapturePhotoCount` is eight on this device, so eight seconds is
    /// the most a single bracket delivers at one second a frame. Longer requests
    /// chain further brackets rather than quietly returning a shorter exposure,
    /// which is the failure this whole feature just came out of.
    func fireBracket(seconds: Double,
                             into accumulator: StackedStillAccumulator,
                             soFar: Double,
                             handheldShake: Double?) {
        guard let device else {
            finishStackedStill(accumulator, error: nil)
            return
        }
        let output = photoOutput

        let metered = CMTimeGetSeconds(device.exposureDuration)
        let meteredISO = device.iso
        let format = device.activeFormat

        // How long one frame may stay open. On a rested phone that is whatever the
        // sensor allows; in a hand it is whatever the hand allows, which is the only
        // difference between the two modes now.
        //
        // Handheld night used to take a different route entirely - stacking
        // viewfinder frames - and delivered 1200x1600, one and a nine-tenths
        // megapixels against the twelve of an ordinary photograph. It gathered a lot
        // of light doing it, sixty frames in two seconds, but the measurement said
        // that was unnecessary: at ISO 315 against a floor of 54, six frames reach
        // base-sensitivity quality. Six. One bracket carries eight, at full size,
        // and finishes sooner than the sixty did.
        let longest: Double
        if let shake = handheldShake {
            let radiansPerPixel = 7.5e-4 / Double(max(currentZoom, 1))
            let tolerance = 3 * radiansPerPixel
            longest = min(1.0 / 8, max(1.0 / 250, tolerance / max(shake, 0.012)))
        } else {
            longest = min(1.0, CMTimeGetSeconds(format.maxExposureDuration))
        }
        guard metered > 0, meteredISO > 0, longest > 0 else {
            finishStackedStill(accumulator, error: nil)
            return
        }

        // Restate the meter's exposure at the longest frame available. If that
        // would take the sensitivity below the sensor floor the scene is bright
        // enough that a full second would blow out, so the frame shortens instead
        // and nothing is over-exposed.
        var perFrame = longest
        var iso = meteredISO * Float(metered / perFrame)
        if iso < format.minISO {
            iso = format.minISO
            perFrame = metered * Double(meteredISO / format.minISO)
        }
        iso = min(max(iso, format.minISO), format.maxISO)

        // How many frames it actually takes, which is not how many the duration
        // would allow.
        //
        // At a correct exposure the signal-to-noise of one frame goes as the
        // reciprocal square root of the sensitivity, and stacking N frames
        // multiplies it by the square root of N. So to reach the quality of a single
        // frame taken at the sensor's base sensitivity:
        //
        //     N = ISO / minISO
        //
        // The last test commanded eight frames at ISO 54 - the floor itself - so N
        // was one, and the seventy-two frames that followed were reducing the noise
        // of an image that had none. Eight seconds of waiting bought nothing, and
        // the log had been saying so without anyone reading it that way.
        //
        // The floor of one full bracket is deliberate: eight frames still divide the
        // noise by 2.8 and smooth motion a little, they cost about a second, and
        // stopping at a single frame would make this indistinguishable from an
        // ordinary photograph.
        //
        // What this gives up is honest and worth stating: in a bright scene the
        // capture no longer lasts the requested seconds, so it no longer smooths
        // moving water for that long either. In a dark scene - the case this mode
        // exists for - the sensitivity is above the floor, N is large, and the full
        // duration is used.
        let needed = max(1, Int((Double(iso) / Double(format.minISO)).rounded(.up)))
        let allowedByDuration = max(1, Int((seconds / perFrame).rounded()))

        // Forty is a ceiling on patience rather than on quality. In a scene dark
        // enough to pin the sensitivity near its maximum the rule asks for hundreds
        // of frames, which at bracket speed is a minute of standing still. Forty
        // divides the noise by six and is over in a few seconds; the shortfall is
        // logged rather than hidden.
        let patienceLimit = 40
        let target = max(8, min(min(needed, allowedByDuration), patienceLimit))
        if needed > patienceLimit, accumulator.count == 0 {
            Diagnostics.log(String(format:
                "stack: %d frames would reach base-ISO quality at ISO %.0f; taking %d",
                needed, Double(iso), target))
        }
        let bracketFloor = min(output.maxBracketedCapturePhotoCount, 8)

        let stillToTake = max(0, target - accumulator.count)
        guard stillToTake > 0 else {
            Diagnostics.log(String(format:
                "stack: %d frames is enough at ISO %.0f (floor %.0f), stopping early",
                accumulator.count, Double(iso), Double(format.minISO)))
            finishStackedStill(accumulator, error: nil)
            return
        }

        let remaining = max(0, seconds - soFar)
        let wanted = max(1, Int((remaining / perFrame).rounded()))
        let count = min(bracketFloor, min(wanted, stillToTake))

        let exposure = CMTime(seconds: perFrame, preferredTimescale: 1_000_000)
        let bracketed = (0..<count).map { _ in
            AVCaptureManualExposureBracketedStillImageSettings
                .manualExposureSettings(exposureDuration: exposure, iso: iso)
        }

        let settings: AVCapturePhotoBracketSettings
        if output.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoBracketSettings(
                rawPixelFormatType: 0,
                processedFormat: [AVVideoCodecKey: AVVideoCodecType.hevc],
                bracketedSettings: bracketed)
        } else {
            settings = AVCapturePhotoBracketSettings(
                rawPixelFormatType: 0,
                processedFormat: nil,
                bracketedSettings: bracketed)
        }

        // Optical stabilisation during the bracket, which AVFoundation offers here
        // and nowhere in the viewfinder path. It is the one piece of Apple's own
        // low-light machinery a third-party app is actually handed.
        if output.isLensStabilizationDuringBracketedCaptureSupported {
            settings.isLensStabilizationEnabled = true
        }
        applyShutterSound(to: settings)
        // Asked for at the size it will actually be kept at. The 48-megapixel
        // format exists on this device and two half-float buffers of it come to
        // 780 MB, for a difference nobody can see in a stacked night frame.
        let wantedDimensions = maxPhotoDimensions.width > 0 ? maxPhotoDimensions
                                                            : defaultPhotoDimensions
        if wantedDimensions.width > 0 {
            let pixels = Int(wantedDimensions.width) * Int(wantedDimensions.height)
            if pixels > 25_000_000, let smaller = device.activeFormat.supportedMaxPhotoDimensions
                .filter({ Int($0.width) * Int($0.height) <= 25_000_000 })
                .max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
                settings.maxPhotoDimensions = smaller
            } else {
                settings.maxPhotoDimensions = wantedDimensions
            }
        }

        Diagnostics.log(String(format:
            "stack: metered %.4fs ISO %.0f -> commanding %d x %.3fs at ISO %.0f "
            + "(%d of %d frames needed for base-ISO quality, %.1fs elapsed, stabilised=%@)",
            metered, Double(meteredISO), count, perFrame, Double(iso),
            accumulator.count + count, target,
            soFar + Double(count) * perFrame,
            settings.isLensStabilizationEnabled ? "yes" : "no"))

        let id = settings.uniqueID
        let collector = StackedStillCollector { [weak self] frames, metadata, error in
            guard let self else { return }
            self.sessionQueue.async {
                self.stacking[id] = nil

                // Folded in as each bracket lands rather than held to the end: at a
                // tenth of a second a frame, eight seconds is eighty of them, and
                // eighty full-resolution images resident at once is not a thing a
                // phone will do.
                //
                // Synchronously on the stack queue rather than the session queue -
                // each fold is a full-resolution render, and the session queue is
                // what the next bracket has to be requested from.
                self.stackQueue.sync { for frame in frames { accumulator.add(frame) } }
                if self.stackMetadata.isEmpty { self.stackMetadata = metadata }
                let done = soFar + Double(frames.count) * perFrame

                // Against the frames that will actually be taken. Tracking the
                // requested seconds made the ring stop short whenever the capture
                // ended early, which reads as a failure rather than as a finish.
                let progress = Double(accumulator.count) / Double(max(target, 1))
                DispatchQueue.main.async {
                    self.longExposureProgress = min(1, progress)
                }

                if let error {
                    Diagnostics.log("stack: bracket failed - \(error.localizedDescription)")
                    self.finishStackedStill(accumulator, error: error)
                } else if accumulator.count < target, !frames.isEmpty {
                    self.fireBracket(seconds: seconds, into: accumulator, soFar: done,
                                     handheldShake: handheldShake)
                } else {
                    self.finishStackedStill(accumulator, error: nil)
                }
            }
        }

        stacking[id] = collector
        output.capturePhoto(with: settings, delegate: collector)
    }

    func finishStackedStill(_ accumulator: StackedStillAccumulator, error: Error?) {
        let captured = settingsProvider()

        // The camera comes back first, and does not wait for the picture to be
        // developed. Restoring the session is what returns the viewfinder to the
        // photographer; making that queue behind seconds of colour work is why the
        // app looked frozen after a stack finished.
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.forcesWideAngle {
                self.forcesWideAngle = false
                self.rebuildSession()
            }
            DispatchQueue.main.async {
                self.isCapturing = false
                self.longExposureProgress = 0
            }
        }

        guard let merged = accumulator.image else {
            Diagnostics.log("stack: nothing came back from the bracket")
            if let error { DispatchQueue.main.async { self.lastError = error.localizedDescription } }
            return
        }

        Diagnostics.log(String(format:
            "stack: merged %d frames at %.0fx%.0f, %d aligned, %d rejected, mean shift %.1f px",
            accumulator.count, merged.extent.width, merged.extent.height,
            accumulator.aligned, accumulator.rejected, Double(accumulator.meanShift)))

        stackQueue.async { [weak self] in
            guard let self else { return }

            // Lifted before grading, as the viewfinder stack is: the look, the black
            // point and the grain all expect a frame at a sensible brightness.
            let lifted = self.pipeline.liftStackedFrame(merged)
            let pair = self.pipeline.processPair(lifted, source: .cameraPreview,
                                                 settings: captured)
            // The bracket's metadata has no position in it - brackets have no
            // file customizer - so it is added here for the encoded outputs.
            var metadata = self.stackMetadata
            if let location = self.stackLocation {
                metadata[kCGImagePropertyGPSDictionary as String] =
                    LocationProvider.gpsDictionary(for: location)
            }
            var still = StillResult(rawData: nil,
                                    neutral: pair.neutral,
                                    looked: pair.looked,
                                    metadata: metadata,
                                    disparity: nil,
                                    settings: captured)
            still.location = self.stackLocation
            DispatchQueue.main.async { self.onStillCaptured?(still) }
        }
    }

    func capturePhoto() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            DispatchQueue.main.async { self.isCapturing = true }

            // Mirroring set at the press, so the switch in Settings takes effect
            // on the next selfie without the session being rebuilt. The preview is
            // always mirrored on the front camera; this decides whether the file is.
            if let connection = self.photoOutput.connection(with: .video),
               connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = self.position == .front && SettingsStore.mirrorSelfies
            }

            let settings = self.makePhotoSettings()
            let looks = self.settingsProvider()

            let pressed = CACurrentMediaTime()
            self.darkroomLock.withLock { self.stillsInDarkroom += 1 }
            self.updateDarkroomTask()
            let delegate = PhotoCaptureDelegate(
                pipeline: self.pipeline,
                location: self.locationProvider?(),
                previewMean: self.lastPreviewMean,
                previewSpread: self.lastPreviewSpread,
                settings: looks,
                isRawExpected: self.captureFormat != .processed && !self.prefersProcessed,
                onExposed: { [weak self] in
                    // The shutter comes back here, not when the file is saved.
                    //
                    // It used to stay disabled until the photograph had been
                    // developed, graded and written - at 48 megapixels, most of
                    // ten seconds in which the camera could not be used. A camera
                    // is ready again when its sensor is; the darkroom can take as
                    // long as it likes behind that.
                    Diagnostics.log(String(format: "timing: sensor done %.2fs after the press",
                                           CACurrentMediaTime() - pressed))
                    DispatchQueue.main.async { self?.isCapturing = false }
                }
            ) { [weak self] result in
                guard let self else { return }
                self.sessionQueue.async { self.inFlight[settings.uniqueID] = nil }
                Diagnostics.log(String(format: "timing: developed %.2fs after the press",
                                       CACurrentMediaTime() - pressed))
                DispatchQueue.main.async {
                    self.isCapturing = false
                    switch result {
                    case let .success(still):
                        self.onStillCaptured?(still)
                    case let .failure(error):
                        self.stillLeftDarkroom()
                        self.lastError = error.localizedDescription
                    }
                }
            }

            self.inFlight[settings.uniqueID] = delegate
            self.photoOutput.capturePhoto(with: settings, delegate: delegate)
        }
    }

    /// Whether the suite's shutter sound replaces the system's: with the Sounds
    /// switch on and its "Windows, drops, capture" type too, where this phone
    /// allows the system sound to be silenced. Not in the countries whose law
    /// requires it (Japan, Korea): there the system sound stays, and the
    /// suite's is not added on top of it. Either switch off, the shutter is
    /// the system's, as it was with Sounds off before the types.
    var replacesShutterSound: Bool {
        KaonaSounds.plays(.shutter) && photoOutput.isShutterSoundSuppressionSupported
    }

    func applyShutterSound(to settings: AVCapturePhotoSettings) {
        if replacesShutterSound { settings.isShutterSoundSuppressionEnabled = true }
    }

    func makePhotoSettings() -> AVCapturePhotoSettings {
        let formats = prefersProcessed ? [] : photoOutput.availableRawPhotoPixelFormatTypes

        let rawFormat = formats.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) })
            ?? formats.first(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) })

        let settings: AVCapturePhotoSettings
        if let rawFormat {
            settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat,
                                              rawFileType: .dng,
                                              processedFormat: nil,
                                              processedFileType: nil)
        } else if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        } else {
            settings = AVCapturePhotoSettings()
        }
        settings.photoQualityPrioritization = .quality
        if photoOutput.supportedFlashModes.contains(flashMode) {
            settings.flashMode = flashMode
        }
        settings.isDepthDataDeliveryEnabled = photoOutput.isDepthDataDeliveryEnabled
        applyShutterSound(to: settings)

        // Always ask the open device for everything it has. Which device is open
        // is already the answer to the resolution question.
        let wanted = maxPhotoDimensions.width > 0 ? maxPhotoDimensions : defaultPhotoDimensions
        if wanted.width > 0 {
            settings.maxPhotoDimensions = wanted
        }
        return settings
    }
}
