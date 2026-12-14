package com.lucasmoreau.kaona.camera

import android.annotation.SuppressLint
import android.content.ContentValues
import android.content.Context
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.os.Environment
import android.provider.MediaStore
import android.util.Range
import android.util.Size
import android.view.OrientationEventListener
import android.view.Surface
import androidx.annotation.OptIn
import androidx.camera.camera2.interop.Camera2CameraControl
import androidx.camera.camera2.interop.Camera2CameraInfo
import androidx.camera.camera2.interop.Camera2Interop
import androidx.camera.camera2.interop.CaptureRequestOptions
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.Camera
import androidx.camera.core.CameraEffect
import androidx.camera.core.CameraSelector
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.ImageProxy
import androidx.camera.core.MeteringPoint
import androidx.camera.core.Preview
import androidx.camera.core.UseCaseGroup
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.extensions.ExtensionMode
import androidx.camera.extensions.ExtensionsManager
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.video.FallbackStrategy
import androidx.camera.video.MediaStoreOutputOptions
import androidx.camera.video.Quality
import androidx.camera.video.QualitySelector
import androidx.camera.video.Recorder
import androidx.camera.video.Recording
import androidx.camera.video.VideoCapture
import androidx.camera.video.VideoRecordEvent
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import com.google.common.util.concurrent.ListenableFuture
import com.lucasmoreau.kaona.app.Diagnostics
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** What the sensor gave for one press: the camera's JPEG, and how to turn it upright. */
class Capture(val jpeg: ByteArray, val rotationDegrees: Int, val front: Boolean)

/** How the camera is doing, for the viewfinder. */
enum class CameraStatus { IDLE, RUNNING, UNAVAILABLE }

/** Focus as the AF chip shows it. */
enum class FocusMode { AUTO, LOCK, MANUAL }

/** What the hardware offers, read once the camera is open. */
data class CameraAbilities(
    val zooms: List<Float> = listOf(1f),
    val minZoom: Float = 1f,
    val maxZoom: Float = 1f,
    /** 35 mm-equivalent focal length at 1x. */
    val focal35: Float = 24f,
    val exposureRange: ClosedFloatingPointRange<Float> = -2f..2f,
    val exposureStep: Float = 1f / 3f,
    val isoRange: IntRange = 50..3200,
    /** Shutter bounds in nanoseconds, the slow end capped at one second. */
    val shutterRange: LongRange = 125_000L..250_000_000L,
    val manualSensor: Boolean = false,
    val minFocusDistance: Float = 0f,
    val hasFlash: Boolean = false,
    val hasFront: Boolean = true,
    val nightAvailable: Boolean = false,
    /** Whether the camera itself takes an exposure compensation - not under some night extensions. */
    val compensation: Boolean = true,
)

/**
 * The camera: a preview drawn through the look by [processor], stills taken
 * as the camera's own JPEG and graded afterwards by the same pipeline, video
 * recorded through the look, and every control the iPhone has that Android
 * can honestly offer.
 */
@OptIn(ExperimentalCamera2Interop::class)
class KaonaCamera(private val context: Context) {
    val processor = LookSurfaceProcessor()

    /**
     * Which way up the phone is held. The interface stays upright, as the
     * iPhone's does in photo mode; stills and clips follow the phone, so a
     * photograph taken on its side is saved the right way round.
     */
    private var targetRotation = Surface.ROTATION_0
    private val orientation = object : OrientationEventListener(context) {
        override fun onOrientationChanged(degrees: Int) {
            if (degrees == ORIENTATION_UNKNOWN) return
            val rotation = when (degrees) {
                in 45 until 135 -> Surface.ROTATION_270
                in 135 until 225 -> Surface.ROTATION_180
                in 225 until 315 -> Surface.ROTATION_90
                else -> Surface.ROTATION_0
            }
            if (rotation == targetRotation) return
            targetRotation = rotation
            imageCapture?.targetRotation = rotation
            // A clip keeps the orientation it started with.
            if (recording == null) videoCapture?.targetRotation = rotation
        }
    }

    private var provider: ProcessCameraProvider? = null
    private var extensions: ExtensionsManager? = null
    private var camera: Camera? = null
    private var imageCapture: ImageCapture? = null
    private var videoCapture: VideoCapture<Recorder>? = null
    private var recording: Recording? = null
    private var manualOptions: CaptureRequestOptions.Builder = CaptureRequestOptions.Builder()

    private val statusState = MutableStateFlow(CameraStatus.IDLE)
    val status: StateFlow<CameraStatus> get() = statusState
    private val abilitiesState = MutableStateFlow(CameraAbilities())
    val abilities: StateFlow<CameraAbilities> get() = abilitiesState
    private val zoomState = MutableStateFlow(1f)
    val zoom: StateFlow<Float> get() = zoomState
    /** Seconds filmed so far, null when not recording. */
    private val recordingState = MutableStateFlow<Double?>(null)
    val recordedSeconds: StateFlow<Double?> get() = recordingState
    /** The exposure the camera chose last, for the manual dials to start from. */
    @Volatile var lastIso: Int = 100
        private set
    @Volatile var lastShutterNs: Long = 8_333_333L
        private set

    var front = false
        private set
    var videoMode = false
        private set
    var night = false
        private set

    /**
     * (Re)opens the camera for photo or video, back or front, with or without
     * the manufacturer's night processing. Night cannot take an effect, so in
     * night the viewfinder shows the camera's own picture and the look is
     * applied to the photograph.
     */
    suspend fun bind(owner: LifecycleOwner, view: PreviewView, front: Boolean, video: Boolean, night: Boolean,
                     videoQuality: String = "FHD", videoFps: Int = 30, stabilisation: Boolean = true) {
        this.front = front
        this.videoMode = video
        val provider = provider ?: await(ProcessCameraProvider.getInstance(context)).also { provider = it }
        val manager = extensions ?: runCatching { await(ExtensionsManager.getInstanceAsync(context, provider)) }
            .getOrNull().also { extensions = it }
        val baseSelector = if (front) CameraSelector.DEFAULT_FRONT_CAMERA else CameraSelector.DEFAULT_BACK_CAMERA
        val nightAvailable = !front && manager?.isExtensionAvailable(baseSelector, ExtensionMode.NIGHT) == true
        this.night = night && nightAvailable && !video
        val selector = if (this.night) manager!!.getExtensionEnabledCameraSelector(baseSelector, ExtensionMode.NIGHT)
        else baseSelector

        val fourThree = AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY
        val previewBuilder = Preview.Builder()
            .setResolutionSelector(ResolutionSelector.Builder()
                .setAspectRatioStrategy(if (video) AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY else fourThree)
                .build())
        // The exposure the camera chooses, read off every frame: the manual
        // dials start from it, as on the iPhone.
        Camera2Interop.Extender(previewBuilder).setSessionCaptureCallback(object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult) {
                result.get(CaptureResult.SENSOR_SENSITIVITY)?.let { lastIso = it }
                result.get(CaptureResult.SENSOR_EXPOSURE_TIME)?.let { lastShutterNs = it }
            }
        })
        if (video && stabilisation) previewBuilder.setPreviewStabilizationEnabled(true)
        val preview = previewBuilder.build()
        preview.setSurfaceProvider(view.surfaceProvider)

        val group = UseCaseGroup.Builder().addUseCase(preview)
        if (video) {
            val quality = when (videoQuality) {
                "UHD" -> Quality.UHD
                "HD" -> Quality.HD
                else -> Quality.FHD
            }
            val recorder = Recorder.Builder()
                .setQualitySelector(QualitySelector.from(quality, FallbackStrategy.lowerQualityOrHigherThan(Quality.HD)))
                .build()
            val builder = VideoCapture.Builder(recorder).setTargetFrameRate(Range(videoFps, videoFps))
                .setTargetRotation(targetRotation)
            if (stabilisation) builder.setVideoStabilizationEnabled(true)
            videoCapture = builder.build().also { group.addUseCase(it) }
            imageCapture = null
        } else {
            imageCapture = ImageCapture.Builder()
                .setCaptureMode(ImageCapture.CAPTURE_MODE_MAXIMIZE_QUALITY)
                .setResolutionSelector(
                    ResolutionSelector.Builder()
                        .setAspectRatioStrategy(fourThree)
                        .setResolutionStrategy(ResolutionStrategy(Size(4000, 3000),
                            ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER))
                        .build(),
                )
                .setJpegQuality(100)
                .setTargetRotation(targetRotation)
                .build().also { group.addUseCase(it) }
            videoCapture = null
        }
        val useCases = group.build().useCases
        // The look in the viewfinder, night mode included when the phone lets
        // an effect run beside its night extension - otherwise night mode shows
        // the camera's own picture, and the look is applied to the photograph.
        fun grouped(withEffect: Boolean): UseCaseGroup {
            val builder = UseCaseGroup.Builder()
            useCases.forEach { builder.addUseCase(it) }
            if (withEffect) {
                builder.addEffect(processor.effect(if (video) CameraEffect.PREVIEW or CameraEffect.VIDEO_CAPTURE else CameraEffect.PREVIEW))
            }
            return builder.build()
        }

        try {
            provider.unbindAll()
            val opened = try {
                provider.bindToLifecycle(owner, selector, grouped(withEffect = true)).also { lookLive = true }
            } catch (e: Exception) {
                if (!this.night) throw e
                Diagnostics.log("camera: night extension refuses the look's effect - ${e.message}")
                provider.unbindAll()
                provider.bindToLifecycle(owner, selector, grouped(withEffect = false)).also { lookLive = false }
            }
            camera = opened
            if (orientation.canDetectOrientation()) orientation.enable()
            manualOptions = CaptureRequestOptions.Builder()
            readAbilities(opened, nightAvailable)
            opened.cameraInfo.zoomState.observe(owner) { zoomState.value = it.zoomRatio }
            statusState.value = CameraStatus.RUNNING
            Diagnostics.log("camera: ${if (front) "front" else "back"} ${if (video) "video" else "photo"}" +
                (if (this.night) " night" + (if (lookLive) " with the look live" else " without the look") else "") +
                ", zooms ${abilitiesState.value.zooms}")
        } catch (e: Exception) {
            Diagnostics.log("camera: could not open - ${e.message}")
            statusState.value = CameraStatus.UNAVAILABLE
        }
    }

    private fun readAbilities(camera: Camera, nightAvailable: Boolean) {
        val info = camera.cameraInfo
        val camera2 = Camera2CameraInfo.from(info)
        val zoom = info.zoomState.value
        val minZoom = zoom?.minZoomRatio ?: 1f
        val maxZoom = zoom?.maxZoomRatio ?: 1f
        // Lens buttons the way a photographer reads them; the wide end is the
        // ultra-wide's own ratio, the long end stops at what is optical on most
        // phones. Beyond, pinching.
        val zooms = buildList {
            if (minZoom < 0.95f) add((minZoom * 10).roundToInt() / 10f)
            add(1f)
            if (maxZoom >= 2f) add(2f)
            if (maxZoom >= 3f) add(3f)
        }
        val focal = camera2.getCameraCharacteristic(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.firstOrNull()
        val sensor = camera2.getCameraCharacteristic(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
        val focal35 = if (focal != null && sensor != null) {
            val diagonal = sqrt(sensor.width * sensor.width + sensor.height * sensor.height)
            focal * 43.27f / diagonal
        } else 24f
        val exposure = info.exposureState
        val step = exposure.exposureCompensationStep.toFloat().takeIf { it > 0f } ?: (1f / 3f)
        val range = exposure.exposureCompensationRange
        val iso = camera2.getCameraCharacteristic(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)
        val shutter = camera2.getCameraCharacteristic(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)
        val capabilities = camera2.getCameraCharacteristic(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES)
        val manual = capabilities?.contains(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR) == true
        val minFocus = camera2.getCameraCharacteristic(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0f
        // What the phone lets an app capture, for deciding whether a full-resolution
        // switch like the iPhone's 48 MP one can be offered: the ordinary JPEG
        // sizes, the high-resolution ones, and whether the sensor has a
        // maximum-resolution mode at all.
        runCatching {
            val map = camera2.getCameraCharacteristic(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            val largest = map?.getOutputSizes(android.graphics.ImageFormat.JPEG)?.maxByOrNull { it.width * it.height }
            val high = map?.getHighResolutionOutputSizes(android.graphics.ImageFormat.JPEG)?.maxByOrNull { it.width * it.height }
            val ultra = capabilities?.contains(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_ULTRA_HIGH_RESOLUTION_SENSOR) == true
            val raw = capabilities?.contains(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_RAW) == true
            Diagnostics.log("camera: jpeg up to $largest, high resolution ${high ?: "none"}, " +
                "maximum-resolution sensor $ultra, raw $raw")
        }
        abilitiesState.value = CameraAbilities(
            zooms = zooms,
            minZoom = minZoom,
            maxZoom = maxZoom,
            focal35 = focal35,
            // Where the camera takes none, the same two stops either way, applied in the picture.
            exposureRange = if (exposure.isExposureCompensationSupported) {
                (range.lower * step).coerceAtLeast(-2f)..(range.upper * step).coerceAtMost(2f)
            } else -2f..2f,
            compensation = exposure.isExposureCompensationSupported,
            exposureStep = step,
            isoRange = (iso?.lower ?: 50)..(iso?.upper ?: 3200),
            shutterRange = (shutter?.lower ?: 125_000L)..minOf(shutter?.upper ?: 250_000_000L, 1_000_000_000L),
            manualSensor = manual,
            minFocusDistance = minFocus,
            hasFlash = info.hasFlashUnit(),
            hasFront = provider?.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA) == true,
            nightAvailable = nightAvailable,
        )
    }

    fun setZoom(ratio: Float) {
        val a = abilitiesState.value
        camera?.cameraControl?.setZoomRatio(ratio.coerceIn(a.minZoom, a.maxZoom))
    }

    /** Exposure compensation in stops, snapped to what the hardware steps by. */
    fun setExposureBias(stops: Float) {
        val step = abilitiesState.value.exposureStep
        camera?.cameraControl?.setExposureCompensationIndex((stops / step).roundToInt())
    }

    /** Shutter and ISO commanded, or [enabled] false to hand exposure back. */
    /**
     * For a long exposure on something steady: the light the meter chose, in
     * as few frames as the sensor allows - a second each at most - at the
     * lowest sensitivity that keeps it, so the frames run together and the
     * noise the sum has to average away is as little as it can be. Returns the
     * frame time.
     */
    fun openShutterWide(): Long {
        val abilities = abilitiesState.value
        val light = lastIso.toDouble() * lastShutterNs
        val longest = minOf(1_000_000_000L, abilities.shutterRange.last)
        val iso = abilities.isoRange.first
        val time = (light / iso).toLong().coerceIn(lastShutterNs.coerceAtMost(longest), longest)
        val gain = (light / time).roundToInt().coerceIn(abilities.isoRange.first, abilities.isoRange.last)
        Diagnostics.log("long: metered ${lastShutterNs / 1000} us ISO $lastIso -> ${time / 1000} us ISO $gain")
        setManualExposure(true, gain, time)
        return time
    }

    /**
     * How far the sensor's picture is turned from the portrait screen - what a
     * frame read back in the sensor's own orientation needs to stand upright.
     */
    val sensorRotationDegrees: Int
        get() = camera?.cameraInfo?.getSensorRotationDegrees(Surface.ROTATION_0) ?: 90

    /** Whether the viewfinder shows the look - false only under a night extension that refuses effects. */
    @Volatile var lookLive: Boolean = true
        private set

    /** The demo's stand-in camera: running, with the controls a phone like the Galaxy S24+ offers. */
    fun showDemo() {
        abilitiesState.value = CameraAbilities(
            zooms = listOf(0.6f, 1f, 2f, 3f), minZoom = 0.6f, maxZoom = 30f, focal35 = 23f,
            manualSensor = true, minFocusDistance = 10f, hasFlash = true, hasFront = true, nightAvailable = true,
        )
        statusState.value = CameraStatus.RUNNING
    }

    /** Which way the phone is held, as degrees to turn a picture upright that was taken in the interface's portrait. */
    val deviceRotationDegrees: Int
        get() = when (targetRotation) {
            Surface.ROTATION_90 -> 270
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 90
            else -> 0
        }

    fun setManualExposure(enabled: Boolean, iso: Int, shutterNs: Long) {
        manualOptions = if (enabled) {
            manualOptions
                .setCaptureRequestOption(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_OFF)
                .setCaptureRequestOption(CaptureRequest.SENSOR_SENSITIVITY, iso)
                .setCaptureRequestOption(CaptureRequest.SENSOR_EXPOSURE_TIME, shutterNs)
                .setCaptureRequestOption(CaptureRequest.SENSOR_FRAME_DURATION, max(shutterNs, 33_333_333L))
        } else {
            manualOptions
                .clearCaptureRequestOption(CaptureRequest.CONTROL_AE_MODE)
                .clearCaptureRequestOption(CaptureRequest.SENSOR_SENSITIVITY)
                .clearCaptureRequestOption(CaptureRequest.SENSOR_EXPOSURE_TIME)
                .clearCaptureRequestOption(CaptureRequest.SENSOR_FRAME_DURATION)
        }
        applyOptions()
    }

    /** A focus distance commanded, 0 near ... 1 far; null hands focus back to the camera. */
    fun setManualFocus(position: Float?) {
        manualOptions = if (position != null) {
            val diopters = abilitiesState.value.minFocusDistance * (1f - position.coerceIn(0f, 1f))
            manualOptions
                .setCaptureRequestOption(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_OFF)
                .setCaptureRequestOption(CaptureRequest.LENS_FOCUS_DISTANCE, diopters)
        } else {
            manualOptions
                .clearCaptureRequestOption(CaptureRequest.CONTROL_AF_MODE)
                .clearCaptureRequestOption(CaptureRequest.LENS_FOCUS_DISTANCE)
        }
        applyOptions()
    }

    private fun applyOptions() {
        val control = camera?.cameraControl ?: return
        runCatching { Camera2CameraControl.from(control).setCaptureRequestOptions(manualOptions.build()) }
            .onFailure { Diagnostics.log("camera: manual controls refused - ${it.message}") }
    }

    /**
     * Focuses and meters where the frame was touched. In Auto the camera lets
     * the point go after a few seconds; in Lock it holds it.
     */
    /**
     * Focuses and meters at [point]. Returns false when the camera cannot meter
     * there - as under some night extensions - so the picture can be metered
     * instead.
     */
    fun focus(point: MeteringPoint, lock: Boolean): Boolean {
        val opened = camera ?: return false
        val action = FocusMeteringAction.Builder(point,
            FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE or FocusMeteringAction.FLAG_AWB)
            .apply { if (lock) disableAutoCancel() else setAutoCancelDuration(5, TimeUnit.SECONDS) }
            .build()
        val meters = opened.cameraInfo.isFocusMeteringSupported(
            FocusMeteringAction.Builder(point, FocusMeteringAction.FLAG_AE).build())
        val future = opened.cameraControl.startFocusAndMetering(action)
        future.addListener({
            val focused = runCatching { future.get().isFocusSuccessful }.getOrNull()
            Diagnostics.log("camera: focus and metering at a tap, focused $focused, metering ${if (meters) "by the camera" else "unsupported"}")
        }, ContextCompat.getMainExecutor(context))
        return meters
    }

    fun resetFocus() {
        camera?.cameraControl?.cancelFocusAndMetering()
    }

    /** 0 off, 1 auto, 2 on - the iPhone's three, in its order. */
    fun setFlash(mode: Int) {
        imageCapture?.flashMode = when (mode) {
            1 -> ImageCapture.FLASH_MODE_AUTO
            2 -> ImageCapture.FLASH_MODE_ON
            else -> ImageCapture.FLASH_MODE_OFF
        }
    }

    suspend fun capture(): Capture {
        val capture = imageCapture ?: error("not in photo mode")
        return suspendCancellableCoroutine { continuation ->
            capture.takePicture(ContextCompat.getMainExecutor(context),
                object : ImageCapture.OnImageCapturedCallback() {
                    override fun onCaptureSuccess(image: ImageProxy) {
                        val buffer = image.planes[0].buffer
                        val bytes = ByteArray(buffer.remaining())
                        buffer.get(bytes)
                        val rotation = image.imageInfo.rotationDegrees
                        image.close()
                        continuation.resume(Capture(bytes, rotation, front))
                    }

                    override fun onError(exception: ImageCaptureException) {
                        continuation.resumeWithException(exception)
                    }
                })
        }
    }

    /**
     * Films into DCIM/Kaona, the look recorded with the picture. [onFinished]
     * gets the clip's address, or null when it failed.
     */
    @SuppressLint("MissingPermission")
    fun startRecording(withAudio: Boolean, onFinished: (android.net.Uri?, Double) -> Unit): Boolean {
        val capture = videoCapture ?: return false
        if (recording != null) return false
        // Turns made during the last clip were held back from it; this one
        // starts the way the phone is held now.
        capture.targetRotation = targetRotation
        val name = "KAONA_" + java.text.SimpleDateFormat("yyyyMMdd_HHmmss", java.util.Locale.US).format(java.util.Date())
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, "$name.mp4")
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            put(MediaStore.Video.Media.RELATIVE_PATH, "${Environment.DIRECTORY_DCIM}/Kaona")
        }
        val output = MediaStoreOutputOptions.Builder(context.contentResolver,
            MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY))
            .setContentValues(values)
            .build()
        var pending = capture.output.prepareRecording(context, output)
        if (withAudio && processor.recordingStride <= 1) pending = pending.withAudioEnabled()
        recordingState.value = 0.0
        // Exposure and white balance held from the moment the clip rolls, as
        // on the iPhone, so the meter cannot pump in the middle of a take.
        holdForRecording(true)
        recording = pending.start(ContextCompat.getMainExecutor(context)) { event ->
            when (event) {
                is VideoRecordEvent.Status -> recordingState.value = event.recordingStats.recordedDurationNanos / 1e9
                is VideoRecordEvent.Finalize -> {
                    val seconds = event.recordingStats.recordedDurationNanos / 1e9
                    recordingState.value = null
                    recording = null
                    holdForRecording(false)
                    if (event.hasError()) {
                        Diagnostics.log("video: finished with error ${event.error} - ${event.cause?.message}")
                    }
                    onFinished(if (event.hasError() && event.error != VideoRecordEvent.Finalize.ERROR_NONE &&
                        event.outputResults.outputUri == android.net.Uri.EMPTY) null else event.outputResults.outputUri, seconds)
                }
            }
        }
        return true
    }

    fun stopRecording() {
        recording?.stop()
    }

    private fun holdForRecording(held: Boolean) {
        manualOptions = if (held) {
            manualOptions
                .setCaptureRequestOption(CaptureRequest.CONTROL_AE_LOCK, true)
                .setCaptureRequestOption(CaptureRequest.CONTROL_AWB_LOCK, true)
        } else {
            manualOptions
                .clearCaptureRequestOption(CaptureRequest.CONTROL_AE_LOCK)
                .clearCaptureRequestOption(CaptureRequest.CONTROL_AWB_LOCK)
        }
        applyOptions()
    }

    val isRecording: Boolean get() = recording != null

    /** Lets the camera go while another screen covers it; [bind] brings it back. */
    fun pause() {
        if (recording != null) return
        orientation.disable()
        provider?.unbindAll()
        camera = null
        statusState.value = CameraStatus.IDLE
    }

    fun release() {
        orientation.disable()
        recording?.stop()
        processor.release()
    }

    private suspend fun <T> await(future: ListenableFuture<T>): T = suspendCancellableCoroutine { continuation ->
        future.addListener({
            try {
                continuation.resume(future.get())
            } catch (e: Exception) {
                continuation.resumeWithException(e)
            }
        }, ContextCompat.getMainExecutor(context))
    }
}
