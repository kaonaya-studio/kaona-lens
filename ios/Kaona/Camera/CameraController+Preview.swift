import AVFoundation
import CoreLocation
import CoreImage
import QuartzCore
import UIKit

// MARK: - Live preview frames

// Both, because the audio output posts to the same delegate on the same queue.
extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate,
                            AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if output === audioOutput {
            recorder.append(audio: sampleBuffer)
            return
        }
        guard let onPreviewFrame,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else {
            if !loggedFrameSize {
                loggedFrameSize = true
                Diagnostics.log("viewfinder: a frame arrived with no preview attached")
            }
            return
        }

        // Reduced before the pipeline touches it, and this is the single change
        // that made the viewfinder keep up.
        //
        // The frames arrive at 4032x3024 - twelve megapixels - because the formats
        // that shoot 24 MP stills all deliver that, and there is no format with big
        // stills and a small stream. They are then displayed on roughly 1300 points
        // of glass. Running the whole colour pipeline over nine times the pixels
        // the screen can show, thirty times a second, is what held the preview at
        // 15 fps and made the phone hot.
        //
        // Nothing visible is given up: the result is downscaled for display either
        // way, and the still path is untouched - it develops the raw at full size
        // and never sees this.
        let full = CIImage(cvPixelBuffer: buffer)
        let longEdge = max(full.extent.width, full.extent.height)
        if !loggedFrameSize {
            loggedFrameSize = true
            Diagnostics.log(String(format: "viewfinder: frames arrive at %.0fx%.0f",
                                   full.extent.width, full.extent.height))
        }
        searchForCode(in: buffer)

        // Video keeps every line the format sends. The reduction below exists so the
        // viewfinder is not graded at nine times the pixels the screen can show; a
        // recording is not a viewfinder, and throwing away three quarters of a 4K
        // frame to save work on a preview would be throwing away the recording.
        // Full resolution only while it is being written to a file.
        //
        // Video mode was grading every frame at 4K whether or not anything was being
        // recorded, so simply *being* in video mode cost four times the work of
        // photo mode to feed a screen that cannot show a quarter of it. The
        // viewfinder is a viewfinder until the moment it is also a recording.
        let recording = recorder.state == .recording || wantsRecordingStart

        // Eased while a photograph develops on a hot phone: every other frame, a
        // little smaller, and no meter readbacks. Fifteen even frames a second
        // look like a viewfinder; three and a half ragged ones do not. The
        // darkroom gets the GPU time back and finishes sooner, which ends the
        // easing sooner too. Never in video mode - a recording has its own rate.
        let hot = ProcessInfo.processInfo.thermalState.rawValue
            >= ProcessInfo.ThermalState.serious.rawValue
        let easing = hot && !isVideoMode
            && darkroomLock.withLock { stillsInDarkroom } > 0
        if easing != wasEasing {
            wasEasing = easing
            Diagnostics.log(easing
                ? "viewfinder: eased while a photograph develops on a hot phone"
                : "viewfinder: back to full rate")
        }
        if easing {
            easedFrameSkipped.toggle()
            if easedFrameSkipped { return }
        }

        // Smaller as the phone warms, before it is hot enough to throttle. The
        // difference between 1600 and 1200 pixels on a 1320-pixel-wide preview is
        // hard to see; the difference in heat is not.
        let thermal = ProcessInfo.processInfo.thermalState
        let calm: CGFloat = thermal == .nominal ? 1600 : (thermal == .fair ? 1400 : 1200)
        let ceiling: CGFloat = (isVideoMode && recording) ? 4096 : (easing ? 1100 : calm)
        let reduction = longEdge > ceiling ? ceiling / longEdge : 1
        let image = reduction < 1
            ? full.transformed(by: CGAffineTransform(scaleX: reduction, y: reduction))
            : full

        // At 120 or 240 frames a second the viewfinder shows one in two or one in
        // four while nothing is being recorded: grading every frame for a screen
        // that refreshes at most 120 times a second only heats the phone.
        arrivingFrames &+= 1
        if isVideoMode, !recording, videoFrameRate > 60,
           arrivingFrames % max(1, videoFrameRate / 60) != 0 {
            return
        }

        // A stacked exposure swallows the frames rather than passing them through:
        // the viewfinder shows the average building up, which is the only honest
        // preview of what is actually being recorded.
        if let accumulator = activeAccumulator {
            accumulator.add(image)

            let elapsed = CACurrentMediaTime() - longExposureStart
            let progress = min(1, elapsed / max(longExposureDuration, 0.001))
            DispatchQueue.main.async { self.longExposureProgress = progress }

            if let building = accumulator.image {
                let shown = pipeline.process(building,
                                             source: .cameraPreview,
                                             settings: settingsProvider())
                onPreviewFrame(decorate(shown))
            }
            if elapsed >= longExposureDuration { finishLongExposure() }
            return
        }

        // The photo aspect ratio does not apply to a clip. The format is already
        // sixteen by nine and cropping it again to 4:3 would letterbox the file.
        var frameSettings = settingsProvider()
        if isVideoMode { frameSettings.cropsToAspect = false }
        // A preset's adaptive base, live: the frame measured eight times a
        // second or so, and the correction moved a quarter of the way there each
        // time, so it settles in about a second instead of flickering.
        if AdaptiveBase.applies(to: frameSettings.look) {
            framesSinceAdaptive += 1
            if liveAdaptive == nil || framesSinceAdaptive >= 4 {
                framesSinceAdaptive = 0
                if let measured = pipeline.adaptiveCorrection(forBase: image) {
                    liveAdaptive = liveAdaptive.map { $0.moved(toward: measured, by: 0.25) } ?? measured
                }
            }
            frameSettings.adaptive = liveAdaptive
        } else {
            liveAdaptive = nil
        }
        // With a night or long exposure armed, the frame is lifted as the stack
        // will be - towards Settings' night brightness, six times at most - so
        // the photograph holds no surprise. Measured eight times a second or
        // so, and eased, so the viewfinder does not flicker.
        var shown = image
        if previewsNightLift && activeAccumulator == nil {
            framesSinceLift += 1
            if framesSinceLift >= 4 {
                framesSinceLift = 0
                if let mean = pipeline.meanColour(of: image) {
                    let luma = 0.2126 * mean.r + 0.7152 * mean.g + 0.0722 * mean.b
                    let target = Float(SettingsStore.nightTarget)
                    let gain = luma > 0.001 ? min(max(target / luma, 1), 6) : 1
                    previewLift += (gain - previewLift) * 0.3
                }
            }
            if previewLift > 1.02 {
                shown = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: log2(previewLift)])
            }
        } else {
            previewLift = 1
            framesSinceLift = 4
        }
        let processed = pipeline.process(shown,
                                        source: .cameraPreview,
                                        settings: frameSettings)
        // Recording takes the frame the viewfinder is about to show, which is the
        // whole reason a video mode is affordable here: the colour pipeline has
        // already run over it, at roughly the size 1080p wants.
        // What the screen is given. Normally the processed recipe, but while
        // recording it is the buffer the recorder just rendered - the same picture,
        // already computed, instead of the whole pipeline run a second time.
        var forDisplay = processed

        if wantsRecordingStart {
            wantsRecordingStart = false
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            speedOrigin = time
            lastKeptTime = nil
            keptFrames = 0
            framesDuringTake = 0
            recordedSecondsShadow = 0
            // Sound for normal clips and for slow motion, whose normal-speed
            // ends keep it; a time-lapse skips through time and has none.
            if recorder.start(width: processed.extent.width,
                              height: processed.extent.height,
                              frameRate: videoSpeed == .timeLapse ? 30 : videoFrameRate,
                              hasAudio: videoSpeed != .timeLapse && session.inputs.contains(where: {
                                  ($0 as? AVCaptureDeviceInput)?.device.hasMediaType(.audio) == true
                              })) {
                Diagnostics.log("video: recording at \(videoFrameRate) fps, speed \(videoSpeed.rawValue)"
                                + (videoSpeed == .timeLapse
                                   ? String(format: ", a frame every %.1fs", effectiveLapseInterval) : ""))
                if let out = recordedTime(for: time),
                   let written = recorder.append(processed, at: out) {
                    forDisplay = CIImage(cvPixelBuffer: written)
                }
                DispatchQueue.main.async { self.isRecording = true }
            }
        } else if recorder.state == .recording {
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            framesDuringTake += 1
            if let out = recordedTime(for: time),
               let written = recorder.append(processed, at: out) {
                forDisplay = CIImage(cvPixelBuffer: written)
            }
            // Time spent filming, which is what the counter should say: a
            // time-lapse's clip is far shorter, a slow-motion one far longer.
            let elapsed = CMTimeGetSeconds(CMTimeSubtract(time, speedOrigin ?? recorder.startedAt))
            if Int(elapsed * 2) != Int(recordedSecondsShadow * 2) {
                recordedSecondsShadow = elapsed
                DispatchQueue.main.async { self.recordedSeconds = elapsed }
            }
        }

        // At 100 fps and above the file gets every frame and the screen one in
        // two or four. Drawing, meters and look cards for each one cost time the
        // recorder needed: at 240 fps only 137 to 206 frames a second arrived,
        // and the missing ones are jumps once slowed.
        if isVideoMode, videoFrameRate > 60,
           arrivingFrames % max(1, videoFrameRate / 60) != 0 {
            reportFrameRate()
            return
        }

        reportFrameRate()
        if !easing && recorder.state != .recording { updateLookCardFrame(from: image) }

        // Skipped while recording. Both are GPU-to-CPU readbacks, and a take is the
        // one time the pipeline has nothing spare - the exposure is locked anyway,
        // so the meter has nothing left to say. Skipped while eased, for the same
        // reason.
        if recorder.state != .recording && !easing {
            updatePreviewMean(from: processed)
            updateHistogram(from: processed)
        }
        onPreviewFrame(decorate(forDisplay))
    }
}
