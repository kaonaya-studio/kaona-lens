import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO          // kCGImageDestinationLossyCompressionQuality
import Metal
import UIKit

/// The colour pipeline, shared by the live preview and the captured still.
///
/// Stage order, and it matters:
///
///   1. base render      RAW developed with Apple's boost disabled (still), or the
///                       ISP's own output (preview)
///   2. house tone curve our neutral starting point, so a look always sits on a
///                       predictable base
///   3. white balance    a property of the light, so it belongs to the negative
///   4. halation         likewise: it happens in the emulsion, before any grade
///   5. look             the fitted 3D LUT
///   6. intensity        linear blend back toward stage 4
///   7. vignette         corner falloff, sized from the frame's diagonal
///   8. black point      lifted or crushed
///   9. grain            a Metal kernel, per pixel, driven by local exposure
///  10. crop             centre crop to the chosen framing, last of all
///
/// A note on colour management, because this is where such pipelines usually go
/// quietly wrong. The `CIContext` works in **gamma-encoded sRGB**, not the linear
/// space Core Image defaults to. That is deliberate: the LUTs are fitted on
/// gamma-encoded sRGB values by `tools/fit_lut.py`, so applying them anywhere else
/// gives a plausible-looking but incorrect result. It also buys something
/// valuable — `tools/apply_lut.py` and this pipeline operate on identical numbers,
/// so the desktop tool is a reference implementation you can diff against.
///
/// That diff is exact only at **grain 0**, and only against an already-curved
/// input. Two deliberate divergences: `apply_lut.py` applies no house curve (feed
/// it the curved image if you want to compare stage 3 onward), and its grain is
/// additive with a `4·L·(1−L)` luminance weight where this one is soft-light. The
/// intensity blend does match exactly — both lerp in gamma-encoded sRGB.

/// Channel counts across the tonal range, each normalised against the tallest bar
/// of any channel so the three stay comparable to one another.
struct HistogramData: Equatable {
    var red: [Float]
    var green: [Float]
    var blue: [Float]
}

/// Framing of the delivered image.
///
/// The sensor reads 4:3, so that ratio is the only one that costs nothing; the
/// others are centre crops of it. The DNG is deliberately exempt — raw data has
/// no crop, and throwing sensor rows away in an archival file would be vandalism.
enum AspectRatio: String, CaseIterable, Identifiable {
    case fourThree = "4:3"
    case square = "1:1"
    case sixteenNine = "16:9"

    var id: String { rawValue }

    /// Width over height, for a frame held in portrait.
    var widthOverHeight: CGFloat {
        switch self {
        case .fourThree: return 3.0 / 4.0
        case .square: return 1.0
        case .sixteenNine: return 9.0 / 16.0
        }
    }
}

final class RenderPipeline {

    /// Touches every Metal kernel at launch so a failure is reported once, loudly,
    /// instead of being discovered weeks later.
    ///
    /// `filmGrain` failed to compile for days without anything saying so: the
    /// kernels load lazily on first use, the grain path falls back silently when
    /// one is missing, and the fallback is plausible enough to be mistaken for the
    /// real thing. Every judgement passed on the film grain in that period was in
    /// fact a judgement of the fallback.
    static func preloadKernels() {
        Diagnostics.log("kernels: grain \(grainKernel != nil ? "ok" : "MISSING"), "
                        + "zebra \(zebraKernel != nil ? "ok" : "MISSING"), "
                        + "peaking \(peakingKernel != nil ? "ok" : "MISSING"), "
                        + "lens \(lensKernel != nil ? "ok" : "MISSING"), "
                        + "detail \(localContrastKernel != nil && dehazeKernel != nil ? "ok" : "MISSING")")
    }

    /// Also the space the LUTs were fitted in. Single source of truth.
    static let workingColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    struct Settings {
        var look: Look?
        var intensity: Float = 1.0
        var grain: Float = 0.0
        /// The red bloom around highlights. Zero leaves the image alone.
        var halation: Float = 0.0
        /// Where black sits. Positive lifts it into a faded, printed look;
        /// negative crushes it. Zero leaves the tonality untouched.
        var blackPoint: Float = 0.0
        var aspect: AspectRatio = .fourThree
        /// False when the image already has the framing it should keep. Editing an
        /// imported 16:9 photograph through a pipeline hard-wired to 4:3 quietly
        /// cropped it, which is not a thing an editor may do uninvited.
        var cropsToAspect: Bool = true
        /// Kelvin offset and green/magenta trim, both zero when untouched.
        var temperature: Float = 0
        var tint: Float = 0
        /// Corner darkening. Positive only - a bright-cornered photograph is not a
        /// thing any lens does.
        var vignette: Float = 0
        /// Depth-driven defocus. Needs a disparity map, so it is a still-only
        /// control - the viewfinder shows the scene sharp.
        var bokeh: Float = 0
        /// Corner softness and lateral colour fringing, the marks a real lens
        /// leaves. No depth needed, so this one does reach the viewfinder.
        var lensCharacter: Float = 0
        /// Lightroom's three spatial controls, in its own units (-100...100). A
        /// LUT cannot carry them, so they are applied here, around the look.
        var clarity: Float = 0
        var texture: Float = 0
        var dehaze: Float = 0
        /// The adaptive base for this photograph or frame, when its look is a
        /// preset. See `AdaptiveBase`.
        var adaptive: AdaptiveCorrection? = nil
        static let neutral = Settings(look: nil, intensity: 0, grain: 0)

        /// Clarity, texture and dehaze as the look's preset has them, when the
        /// look came from a Lightroom preset.
        mutating func takeDetail(from look: Look?) {
            guard let preset = look?.preset else {
                clarity = 0; texture = 0; dehaze = 0
                return
            }
            clarity = Float(preset.current("Clarity2012"))
            texture = Float(preset.current("Texture"))
            dehaze = Float(preset.current("Dehaze"))
        }
    }

    enum Source {
        /// A still developed from RAW with a linear tone response — needs the house curve.
        case neutralRAW
        /// A live preview frame the ISP has already tone-mapped — must not be curved twice.
        case cameraPreview
    }

    let ciContext: CIContext
    /// For measurements and thumbnails, so they cannot stall the viewfinder.
    private let offscreenContext: CIContext
    private let metalDevice: MTLDevice

    init?() {
        guard let device = MTLCreateSystemDefaultDevice() else {
            Diagnostics.log("no Metal device")
            return nil
        }
        metalDevice = device
        ciContext = CIContext(mtlDevice: device, options: [
            .workingColorSpace: RenderPipeline.workingColorSpace,
            .workingFormat: CIFormat.RGBAh,       // half float: headroom for the S-curve
            .cacheIntermediates: false,           // preview runs at 30 fps; don't hoard
            .name: "Kaona",
        ])

        // A second context for work nobody is watching.
        //
        // A CIContext is thread-safe, but a readback is not free of the thread it
        // is asked on: `createCGImage` and `render(toBitmap:)` hold the context
        // while they wait for the GPU, so a thumbnail asked for in the background
        // can stall the render that is drawing the viewfinder. Splitting them means
        // the histogram, the exposure meter and the eight look cards can never take
        // the display's turn.
        //
        // `priorityRequestLow` says the same thing to the GPU scheduler: this work
        // may wait, the picture may not.
        offscreenContext = CIContext(mtlDevice: device, options: [
            .workingColorSpace: RenderPipeline.workingColorSpace,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .priorityRequestLow: true,
            .name: "Kaona offscreen",
        ])
    }

    var device: MTLDevice { metalDevice }

    // MARK: - RAW development

    /// Develops a ProRAW/Bayer DNG into our neutral base.
    ///
    /// `boostAmount = 0` is the important line: it switches off Apple's built-in
    /// contrast and saturation boost and gives a linear tone response. That is the
    /// analogue of the "look off" export used to fit the LUT — apply a look on top
    /// of Apple's boosted render instead and it will never match.
    ///
    /// These five values are the knobs to calibrate if the app's output drifts
    /// from the reference. See `docs/calibration.md`.
    ///
    /// `longEdge` asks for a draft: the decoder demosaics straight to that size
    /// instead of developing every photosite and shrinking afterwards. Scaling the
    /// finished image does not do this - Core Image still decodes the whole raw to
    /// produce the small one, which at 48 megapixels on a hot phone was 27 seconds
    /// spent measuring a thousand pixels.
    func developNeutral(rawData: Data, longEdge: CGFloat? = nil) -> CIImage? {
        guard let raw = CIRAWFilter(imageData: rawData, identifierHint: nil) else {
            Diagnostics.log("CIRAWFilter rejected the DNG data")
            return nil
        }
        if let longEdge {
            let native = max(raw.nativeSize.width, raw.nativeSize.height)
            if native > 0 { raw.scaleFactor = Float(min(1, longEdge / native)) }
        }
        raw.boostAmount = 0
        raw.boostShadowAmount = 0
        raw.contrastAmount = 0
        raw.isGamutMappingEnabled = true
        raw.colorNoiseReductionAmount = 0.25
        raw.luminanceNoiseReductionAmount = 0.15
        raw.sharpnessAmount = 0.25
        return raw.outputImage
    }

    // MARK: - Main pipeline

    func process(_ input: CIImage, source: Source, settings: Settings) -> CIImage {
        let extent = input.extent
        var image = input

        switch source {
        case .neutralRAW:
            image = applyHouseCurve(image)
        case .cameraPreview:
            image = matchPreviewToNeutral(image)
        }

        // The common starting point a preset needs, before anything else is
        // done to the frame.
        if let adaptive = settings.adaptive {
            image = AdaptiveBase.apply(image, adaptive)
        }

        // Before the look, not after. Halation happens inside the emulsion at the
        // moment of exposure, so it belongs to the negative the look is then graded
        // from - putting it afterwards would paint a lens artefact onto a finished
        // print.
        image = applyWhiteBalance(image, temperature: settings.temperature,
                                  tint: settings.tint)
        // Before the look, as in Lightroom: haze and local contrast belong to the
        // scene, and the look grades the result.
        image = applyDetail(image, settings: settings)
        image = applyHalation(image, amount: settings.halation)

        let base = image

        if let filter = settings.look?.makeFilter(), settings.intensity > 0.001 {
            filter.setValue(base, forKey: kCIInputImageKey)
            if let looked = filter.outputImage {
                image = blend(base: base, looked: looked, amount: settings.intensity)
            }
        }

        // Before the vignette and after the look: the glass marks the light on its
        // way in, so it precedes the print-side darkening, but modelling it on the
        // ungraded base would let the LUT grade the fringing itself.
        image = applyLensCharacter(image, amount: settings.lensCharacter)
        image = applyVignette(image, amount: settings.vignette)
        image = applyBlackPoint(image, amount: settings.blackPoint)
        image = addGrain(image, amount: settings.grain)

        // Crop last. Cropping first would starve the grain and the look of the
        // pixels they are about to be judged on at the frame edges.
        let bounded = image.cropped(to: extent)
        return settings.cropsToAspect ? cropToAspect(bounded, settings.aspect) : bounded
    }

    /// Centre crop to the requested framing.
    private func cropToAspect(_ image: CIImage, _ aspect: AspectRatio) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, extent.isInfinite == false else {
            return image
        }
        // The ratio is written for a frame held upright. A photograph taken with
        // the phone on its side arrives wider than tall, and cutting a portrait
        // 3:4 out of it threw away 44% of the picture and handed back a portrait.
        var target = aspect.widthOverHeight
        if extent.width > extent.height, target < 1 { target = 1 / target }
        let current = extent.width / extent.height
        if abs(current - target) < 0.001 { return image }

        let rect: CGRect
        if current > target {
            let width = extent.height * target
            rect = CGRect(x: extent.midX - width / 2, y: extent.minY,
                          width: width, height: extent.height)
        } else {
            let height = extent.width / target
            rect = CGRect(x: extent.minX, y: extent.midY - height / 2,
                          width: extent.width, height: height)
        }
        return image.cropped(to: rect)
    }

    /// The two renders a look-on / look-off pair needs, from a single decode.
    ///
    /// Both go through the same `source` handling, so the house curve is applied
    /// identically to each. Only the look stage differs, which is precisely the
    /// difference a LUT fit is meant to measure.
    func processPair(_ input: CIImage,
                     source: Source,
                     settings: Settings) -> (neutral: CIImage, looked: CIImage) {
        // Framing is carried over; everything else is stripped.
        //
        // Carried, because a neutral cropped to 4:3 beside a graded frame cropped
        // to 16:9 is not a comparison of the look - it is a comparison of two
        // different photographs. `Settings.neutral` defaults to 4:3, so anyone
        // shooting square or wide was getting exactly that.
        //
        // Stripped, and that includes white balance: this render is the base every
        // other version is rebuilt from, so anything left in it would be applied
        // twice on the way back.
        var bare = Settings.neutral
        bare.aspect = settings.aspect
        bare.cropsToAspect = settings.cropsToAspect

        return (process(input, source: source, settings: bare),
                process(input, source: source, settings: settings))
    }

    /// The house rendering: an S-curve and the saturation that goes with it.
    ///
    /// Measured, not guessed. The viewfinder and the file were compared on a real
    /// scene and the file came out at 0.511 mean luminance against the viewfinder's
    /// 0.383 - **brighter**, while reading flat. That rules out the obvious reading
    /// of "fade" as darkness and identifies it as the opposite: with no contrast,
    /// values crowd toward the middle, so the mean rises while the deep blacks and
    /// bright highlights that make a picture read as a picture disappear.
    ///
    /// The curve is therefore roughly twice as firm as the one it replaces, pulling
    /// shadows down harder than it pushes highlights up - which also brings the mean
    /// back toward the viewfinder's rather than further from it.
    ///
    /// Saturation comes with it because `boostAmount = 0` removes Apple's colour
    /// boost along with its contrast, and restoring one without the other gives a
    /// contrasty image that still looks lifeless.
    private func applyHouseCurve(_ image: CIImage) -> CIImage {
        // Brought down before anything else, and this is the correction the
        // measurement finally identified. The file was reading 0.557 mean against
        // the viewfinder's 0.403 while carrying *more* contrast, not less - so the
        // complaint was never darkness and never flatness. An image whose spread is
        // healthy but which floats a third of a stop too high has no density: it
        // reads pale and milky, which is what "fade" describes.
        //
        // Gamma rather than a curve point, because `out = in^g` holds black at
        // black and white at white while pulling the middle down, which is exactly
        // the correction wanted and nothing else. 1.45 maps 0.557 onto roughly the
        // 0.40 the viewfinder sits at; it is a property of developing raw with
        // Apple's boost switched off, not of any one scene.
        let grounded = image.applyingFilter("CIGammaAdjust",
                                            parameters: ["inputPower": 1.25])
        // 1.45 overshot. The next reading came back at 0.138 against the
        // viewfinder's 0.181 - a quarter too dark - and 1.25 is what those two
        // numbers imply. The excess it corrects belongs to developing raw with
        // Apple's boost switched off, not to any one scene.

        let curve = CIFilter.toneCurve()
        curve.inputImage = grounded
        curve.point0 = CGPoint(x: 0.00, y: 0.00)
        // Back to gentle. These points were doubled in firmness while chasing a
        // flatness that measurement later showed did not exist, and the correction
        // was left standing after its diagnosis was withdrawn. Measured against the
        // viewfinder the file then carried 17% more contrast than the thing it is
        // meant to match - enough to deepen the shadows and read as "darker" even
        // though the two sit at the same mean.
        //
        // The gamma above handles the level; this only has to add the last touch of
        // shape, and the gamma already contributes some of its own.
        curve.point1 = CGPoint(x: 0.25, y: 0.22)
        curve.point2 = CGPoint(x: 0.50, y: 0.50)
        curve.point3 = CGPoint(x: 0.75, y: 0.78)
        curve.point4 = CGPoint(x: 1.00, y: 1.00)

        guard let curved = curve.outputImage else { return image }

        return curved.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 1.18,
            kCIInputContrastKey: 1.0,      // the curve above does the contrast
            kCIInputBrightnessKey: 0.0,
        ])
    }

    /// Identity, and now on the evidence rather than for want of it.
    ///
    /// The preview comes out of the ISP already tone-mapped while the still is
    /// developed from raw, so the look sits on a different base in each. This was
    /// long a placeholder waiting for the transform between the two to be measured.
    ///
    /// It was measured - every capture logs file/viewfinder ratios - and eleven
    /// readings across ordinary scenes gave:
    ///
    ///     level     median 1.02, range 0.89 - 1.21
    ///     contrast  median 0.93, range 0.86 - 1.18
    ///
    /// Contrast leans below one, but the scatter from scene to scene is larger than
    /// the lean. Applying the median as a fixed correction made the average
    /// mismatch *worse* (9.7% to 10.5%), and the best constant possible - the mean,
    /// 0.966 - improved it to 9.4%, which no one would see. The variation is the
    /// ISP's local tone mapping adapting to each scene, and a fixed transform here
    /// cannot follow it.
    ///
    /// So the two agree to within about ten percent with no bias worth removing.
    /// Reopen this only with new readings that say otherwise; a correction laid on
    /// a lean smaller than its noise is how this project has made pictures worse
    /// before.
    ///
    /// See `docs/calibration.md`.
    private func matchPreviewToNeutral(_ image: CIImage) -> CIImage {
        image
    }

    private func blend(base: CIImage, looked: CIImage, amount: Float) -> CIImage {
        guard amount < 0.999 else { return looked }
        let dissolve = CIFilter(name: "CIDissolveTransition", parameters: [
            kCIInputImageKey: base,
            kCIInputTargetImageKey: looked,
            kCIInputTimeKey: amount,
        ])
        return dissolve?.outputImage ?? looked
    }

    /// Warms or cools the image, and trims the green/magenta axis.
    ///
    /// Placed before the look and before halation, because white balance is a
    /// property of the light that fell on the sensor - it belongs to the negative,
    /// not to the grade laid over it. Grading a wrongly balanced frame and then
    /// correcting the balance afterwards fights the LUT rather than feeding it.
    private func applyWhiteBalance(_ image: CIImage,
                                   temperature: Float,
                                   tint: Float) -> CIImage {
        guard abs(temperature) > 0.001 || abs(tint) > 0.001 else { return image }

        // 6500 K is the neutral point the filter measures everything against; the
        // slider moves the *source* estimate, which is why warming means telling it
        // the light was cooler than it was.
        let filter = CIFilter(name: "CITemperatureAndTint", parameters: [
            kCIInputImageKey: image,
            "inputNeutral": CIVector(x: CGFloat(6500 - temperature * 3000),
                                     y: CGFloat(tint * 120)),
            "inputTargetNeutral": CIVector(x: 6500, y: 0),
        ])
        return filter?.outputImage ?? image
    }

    /// Mean RGB of an image, for checking that a stage produced anything at all.
    ///
    /// Costs a GPU-to-CPU readback, so it is called once per capture from the
    /// still path and never from the viewfinder.
    func meanColour(of image: CIImage) -> (r: Float, g: Float, b: Float)? {
        guard image.extent.width > 1, image.extent.height > 1,
              !image.extent.isInfinite,
              let output = CIFilter(name: "CIAreaAverage", parameters: [
                  kCIInputImageKey: image,
                  kCIInputExtentKey: CIVector(cgRect: image.extent),
              ])?.outputImage
        else { return nil }

        var pixel = [Float](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            offscreenContext.render(output,
                             toBitmap: buffer.baseAddress!,
                             rowBytes: 16,
                             bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                             format: .RGBAf,
                             colorSpace: nil)
        }
        return (pixel[0], pixel[1], pixel[2])
    }

    /// Reports what halation actually did to a frame, rather than what it was
    /// asked to do. Three attempts at this effect failed because the setting and
    /// the result were never compared.
    func reportHalation(on image: CIImage, amount: Float) {
        guard amount > 0.001 else { return }
        let before = meanColour(of: image)
        let after = meanColour(of: applyHalation(image, amount: amount))
        guard let before, let after else {
            Diagnostics.log("halation: could not measure")
            return
        }
        Diagnostics.log(String(format: "halation %.2f: mean %.4f/%.4f/%.4f -> %.4f/%.4f/%.4f",
                     amount, before.r, before.g, before.b, after.r, after.g, after.b))
    }

    /// The red bloom around bright edges.
    ///
    /// Light strong enough to pass through the emulsion reflects off the film base
    /// and re-exposes the layers from behind. Red survives that round trip best -
    /// it penetrates deepest and the anti-halation backing absorbs it least - which
    /// is why the bloom is warm rather than white.
    ///
    /// Unlike grain, this genuinely *is* additive light, so compositing is the
    /// physically correct tool rather than a shortcut.
    private func applyHalation(_ image: CIImage, amount: Float) -> CIImage {
        guard amount > 0.001 else { return image }

        // Linear again, deliberately. The squaring was added to tame an effect
        // that was being doubled by an alpha bug; with that fixed, the same
        // squaring simply suppressed a correct effect across most of the slider.
        let strength = CGFloat(min(max(amount, 0), 1))

        // Luminance drives the bloom, so a bright red lamp and a bright white one
        // halate by the same amount. The colour comes from the film, not the subject.
        let luma = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])

        // Only the top of the scale halates, and it ramps rather than switching on:
        // a hard threshold draws a visible outline around the bright areas.
        // Clamped before anything is done with it. RAW development leaves values
        // above 1.0, the half-float working format keeps them, and an unbounded
        // mask means a one-percent setting is multiplying numbers far larger than
        // one - which is exactly why a whisper of halation once arrived as a shout.
        let bounded = luma.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ])

        let longEdge = max(image.extent.width, image.extent.height)

        // Two components, because that is what a negative actually shows and a
        // single one cannot be. Measurement made this obvious: one broad blur moved
        // the frame's mean correctly and still looked wrong, because spreading the
        // energy evenly over everything bright is a warm haze, not halation.
        //
        // The **core** is the halo proper: only near-clipped highlights, a tight
        // radius, most of the intensity. It is the bright rim you see around a
        // window frame or a street lamp on film.
        //
        // The **diffuse** part is the light that scattered further before coming
        // back through the emulsion: a wider knee, a much larger radius, a fraction
        // of the strength. On its own it is fog; underneath the core it is depth.
        let core = bloom(from: bounded,
                         knee: [0.00, 0.62, 0.80, 0.92, 1.00],
                         response: [0.00, 0.00, 0.18, 0.62, 1.00],
                         radius: max(4.0, longEdge * 0.006),
                         extent: image.extent)

        let diffuse = bloom(from: bounded,
                            knee: [0.00, 0.38, 0.60, 0.82, 1.00],
                            response: [0.00, 0.00, 0.14, 0.48, 1.00],
                            radius: max(12.0, longEdge * 0.030),
                            extent: image.extent)

        let tintedCore = tint(core, strength: strength * 1.00)
        let tintedDiffuse = tint(diffuse, strength: strength * 0.38)

        // Screen, not addition, and it took three wrong turns to arrive here.
        //
        // `CIAdditionCompositing` adds the alpha channel along with the colour, so
        // an opaque bloom over an opaque photograph gave alpha 2 and premultiplied
        // maths then halved the result - halation that *darkened* the frame.
        // Setting the bloom's alpha to zero cured the darkening by deleting the
        // effect: in premultiplied form alpha zero means colour zero by definition,
        // so Core Image quite correctly reduced the whole thing to nothing.
        //
        // Screen is what compositors use for glows: `1 - (1-a)(1-b)`, addition that
        // rolls off as the underlying pixel approaches white. That is also the
        // better physical model, since a highlight already at full density cannot
        // record any more light.
        let withDiffuse = tintedDiffuse.applyingFilter(
            "CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: image])

        return tintedCore
            .applyingFilter("CIScreenBlendMode",
                            parameters: [kCIInputBackgroundImageKey: withDiffuse])
            .cropped(to: image.extent)
    }

    /// One scattering scale: isolate a band of highlights, then spread it.
    ///
    /// `clampedToExtent` before blurring is not optional - blurring an image with
    /// hard edges pulls in the nothing beyond them and darkens the borders.
    private func bloom(from luminance: CIImage,
                       knee: [CGFloat],
                       response: [CGFloat],
                       radius: CGFloat,
                       extent: CGRect) -> CIImage {
        let curved = luminance.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: knee[0], y: response[0]),
            "inputPoint1": CIVector(x: knee[1], y: response[1]),
            "inputPoint2": CIVector(x: knee[2], y: response[2]),
            "inputPoint3": CIVector(x: knee[3], y: response[3]),
            "inputPoint4": CIVector(x: knee[4], y: response[4]),
        ])
        return curved
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: extent)
    }

    /// Warm, and weighted the way the three dye layers actually respond.
    private func tint(_ image: CIImage, strength: CGFloat) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1.00 * strength, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0.38 * strength, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.15 * strength, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
    }

    /// Moves the black end of the scale.
    ///
    /// Applied after the look and before the grain, deliberately. After, because a
    /// LUT was fitted against untouched blacks and lifting them first would feed it
    /// values it never saw. Before, because grain should sit on the final tonality
    /// rather than be lifted along with it.
    /// Lifts a stacked night frame to a sensible brightness.
    ///
    /// This is the step every night mode has and the one this app was missing. The
    /// sensor's own limits are already spent - ISO at its ceiling, the exposure as
    /// long as a hand can hold - and the frame is still dark, because the light
    /// genuinely was not there. What stacking bought is not brightness but
    /// *cleanliness*: a dozen averaged frames carry a fraction of the noise of one,
    /// and can therefore survive a lift that would tear a single frame apart.
    ///
    /// Measured rather than assumed. The gain comes from the frame's own mean, so a
    /// nearly-black room is lifted hard and a dim-but-workable one is barely
    /// touched.
    ///
    /// The target is a setting rather than a constant, and deliberately so: how
    /// bright a night photograph *should* be is a judgement about the picture, not
    /// a fact about the sensor, and it was guessed wrong once already.
    func liftStackedFrame(_ image: CIImage, target: Float? = nil) -> CIImage {
        let target = target ?? SettingsStore.nightTarget
        guard let mean = meanColour(of: image) else { return image }
        let luma = 0.2126 * mean.r + 0.7152 * mean.g + 0.0722 * mean.b
        guard luma > 0.001 else { return image }

        // Six rather than four. At the old ceiling a genuinely dark room could not
        // reach even a modest target, so the cap - not the scene - decided how the
        // photograph came out.
        let gain = min(max(target / luma, 1.0), 6.0)
        guard gain > 1.02 else {
            Diagnostics.log(String(format: "night lift: mean %.3f already at target", luma))
            return image
        }

        Diagnostics.log(String(format: "night lift: mean %.3f -> gain %.2fx (%+.2f EV)",
                               luma, gain, log2(gain)))

        return image.applyingFilter("CIExposureAdjust",
                                    parameters: [kCIInputEVKey: log2(gain)])
    }

    /// Optical defocus, driven by the depth the camera measured.
    ///
    /// `CIDepthBlurEffect` is Apple's own portrait-mode filter, and using it rather
    /// than a hand-rolled blur matters: a naive depth blur bleeds sharp foreground
    /// pixels into the soft background across every silhouette, and getting those
    /// edges right is most of the problem. Aperture is expressed the way lenses
    /// are, so higher is shallower.
    func applyBokeh(_ image: CIImage, disparity: CIImage?, amount: Float) -> CIImage {
        guard amount > 0.001, let disparity else { return image }

        // f/22 is effectively no defocus, f/1.4 is a portrait lens wide open.
        let aperture = 22 - CGFloat(min(max(amount, 0), 1)) * 20.6

        let filter = CIFilter(name: "CIDepthBlurEffect", parameters: [
            kCIInputImageKey: image,
            "inputDisparityImage": disparity,
            "inputAperture": aperture,
        ])
        guard let output = filter?.outputImage else {
            Diagnostics.log("depth blur produced nothing")
            return image
        }
        return output.cropped(to: image.extent)
    }

    private static func colorKernel(_ name: String) -> CIColorKernel? {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: name, fromMetalLibraryData: data)
    }
    private static let localContrastKernel = colorKernel("localContrast")
    private static let darkChannelKernel = colorKernel("darkChannel")
    private static let dehazeKernel = colorKernel("dehaze")

    /// Clarity, texture and dehaze.
    ///
    /// Radii are fractions of the frame, not pixels, so a setting looks the same
    /// on the viewfinder's 1600-pixel frame as on a 48-megapixel still.
    private func applyDetail(_ image: CIImage, settings: Settings) -> CIImage {
        let extent = image.extent
        guard extent.width > 1, extent.height > 1, !extent.isInfinite else { return image }
        let size = max(extent.width, extent.height)
        var result = image

        if abs(settings.dehaze) >= 1, let dark = RenderPipeline.darkChannelKernel,
           let kernel = RenderPipeline.dehazeKernel,
           let channel = dark.apply(extent: extent, arguments: [result]) {
            let veil = channel.clampedToExtent()
                .applyingGaussianBlur(sigma: Double(size) * 0.02)
                .cropped(to: extent)
            result = kernel.apply(extent: extent,
                                  arguments: [result, veil, settings.dehaze / 100]) ?? result
        }

        func contrast(_ value: Float, radius: CGFloat, strength: Float, midtones: Float) {
            guard abs(value) >= 1, let kernel = RenderPipeline.localContrastKernel else { return }
            let blurred = result.clampedToExtent()
                .applyingGaussianBlur(sigma: Double(size * radius))
                .cropped(to: extent)
            result = kernel.apply(extent: extent,
                                  arguments: [result, blurred, value / 100 * strength, midtones])
                ?? result
        }
        contrast(settings.clarity, radius: 0.012, strength: 0.9, midtones: 1)
        contrast(settings.texture, radius: 0.0018, strength: 1.2, midtones: 0.3)
        return result
    }

    private static let lensKernel: CIKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? CIKernel(functionName: "lensCharacter", fromMetalLibraryData: data)
    }()

    /// Corner softness, colour fringing and pupil falloff.
    ///
    /// The field radius comes from the frame's own half-diagonal, so the corners
    /// land at field height 1 whatever the resolution or the aspect ratio. Fixed in
    /// pixels it would put the aberrations in a different place on every crop.
    private func applyLensCharacter(_ image: CIImage, amount: Float) -> CIImage {
        guard amount > 0.001, let kernel = RenderPipeline.lensKernel else { return image }
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return image }

        let halfDiagonal = sqrt(extent.width * extent.width
                                + extent.height * extent.height) / 2
        let center = CIVector(x: extent.midX, y: extent.midY)

        return kernel.apply(extent: extent,
                            roiCallback: { _, rect in rect.insetBy(dx: -8, dy: -8) },
                            arguments: [image, center, Float(halfDiagonal), amount])
            ?? image
    }

    /// Darkens the corners.
    ///
    /// Radius is set from the frame's own diagonal rather than left at the filter's
    /// default, which is expressed in pixels and would therefore fall off at a
    /// completely different place on a 12 MP frame than on a 48 MP one - the same
    /// setting producing two different photographs.
    private func applyVignette(_ image: CIImage, amount: Float) -> CIImage {
        guard amount > 0.001 else { return image }
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return image }

        let diagonal = sqrt(extent.width * extent.width + extent.height * extent.height)
        let filter = CIFilter(name: "CIVignetteEffect", parameters: [
            kCIInputImageKey: image,
            kCIInputCenterKey: CIVector(x: extent.midX, y: extent.midY),
            kCIInputRadiusKey: diagonal * 0.42,
            kCIInputIntensityKey: CGFloat(min(max(amount, 0), 1)) * 1.6,
            "inputFalloff": 0.55,
        ])
        return filter?.outputImage?.cropped(to: extent) ?? image
    }

    private func applyBlackPoint(_ image: CIImage, amount: Float) -> CIImage {
        guard abs(amount) > 0.001 else { return image }
        let shift = CGFloat(min(max(amount, -0.4), 0.4))

        let curve = CIFilter.toneCurve()
        curve.inputImage = image
        if shift > 0 {
            // Lift: black stops being black, and the rest of the scale compresses
            // to meet it. The upper half is left alone so highlights stay put.
            // Firmer than before. Reported as having little effect, and it did: the
            // gamma that grounds the still darkens the shadows, so a quarter of a
            // lift was spent undoing that before it began to show.
            curve.point0 = CGPoint(x: 0.00, y: shift)
            curve.point1 = CGPoint(x: 0.25, y: min(0.25 + shift * 0.80, 0.95))
            curve.point2 = CGPoint(x: 0.50, y: min(0.50 + shift * 0.35, 0.97))
        } else {
            // Crush: everything below the threshold folds into black.
            let depth = -shift
            curve.point0 = CGPoint(x: 0.00, y: 0.00)
            curve.point1 = CGPoint(x: 0.25, y: max(0, 0.25 - depth * 0.85))
            curve.point2 = CGPoint(x: 0.50, y: max(0, 0.50 - depth * 0.30))
        }
        curve.point3 = CGPoint(x: 0.75, y: 0.75)
        curve.point4 = CGPoint(x: 1.00, y: 1.00)
        return curve.outputImage ?? image
    }

    /// A modest JPEG kept in memory so a shot can be reopened, compared against its
    /// neutral version and re-graded without holding a 48 MP frame per photo.
    func previewJPEG(from image: CIImage, maxEdge: CGFloat = 1600, quality: CGFloat = 0.8) -> Data? {
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return nil }
        let scale = min(1, maxEdge / max(extent.width, extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return jpegData(from: small, quality: quality)
    }

    /// The Metal kernel, loaded once. Nil on any device or build where the
    /// metallib is missing, in which case grain falls back to the composite path -
    /// worse looking, but never a crash and never a silently grainless photo.
    private static let grainKernel: CIKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else {
            Diagnostics.log("no default.metallib; grain uses the composite fallback")
            return nil
        }
        do {
            return try CIKernel(functionName: "filmGrain", fromMetalLibraryData: data)
        } catch {
            Diagnostics.log("filmGrain kernel rejected: \(error.localizedDescription)")
            return nil
        }
    }()

    private static let zebraKernel: CIKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else {
            Diagnostics.log("zebras: no metallib")
            return nil
        }
        do {
            let kernel = try CIKernel(functionName: "zebraStripes", fromMetalLibraryData: data)
            Diagnostics.log("zebras: kernel loaded")
            return kernel
        } catch {
            Diagnostics.log("zebras: kernel rejected - \(error.localizedDescription)")
            return nil
        }
    }()

    /// Marks clipping highlights. **Viewfinder only** - never call this on
    /// anything headed for a file.
    /// 0.92 rather than the theoretical 1.0: highlights are gone well before the
    /// numbers reach white, and a warning that only fires on pure white arrives
    /// after the detail has already been lost.
    func applyZebras(_ image: CIImage, threshold: Float = 0.92) -> CIImage {
        guard let kernel = RenderPipeline.zebraKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image, threshold]) ?? image
    }

    private static let peakingKernel: CIKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? CIKernel(functionName: "focusPeaking", fromMetalLibraryData: data)
    }()

    /// Marks in-focus edges. **Viewfinder only.**
    ///
    /// The region of interest is grown by two pixels: the kernel reads its
    /// neighbours, and without saying so Core Image would hand it tiles whose
    /// edges have nothing beyond them.
    func applyPeaking(_ image: CIImage, threshold: Float = 0.10) -> CIImage {
        guard let kernel = RenderPipeline.peakingKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect.insetBy(dx: -2, dy: -2) },
                            arguments: [image, threshold]) ?? image
    }

    /// Grain, per pixel, as a function of the pixel underneath it.
    ///
    /// This is the difference the composite version could not make: the kernel
    /// reads each pixel's own exposure and sizes the grain from it, so the
    /// structure belongs to the image rather than sitting on it.
    private func addGrain(_ image: CIImage, amount: Float) -> CIImage {
        guard amount > 0.001 else { return image }

        guard let kernel = RenderPipeline.grainKernel else {
            return addGrainComposite(image, amount: amount)
        }

        // Grain size follows the frame, but never falls below ~1.8 px. Sub-pixel
        // clumps are white noise by definition - every pixel drawn independently -
        // and once the viewfinder downscales that to the screen it aliases into
        // harsh speckle. It is why grain looked violent in the preview at a
        // setting that is barely there in the file.
        // Finer than before. 1.7 was tuned against a fallback that was never meant
        // to ship and read as coarse dust; the kernel's own noise is three octaves
        // deep and needs far less room to show structure.
        let longEdge = max(image.extent.width, image.extent.height)
        let grainSize = Float(max(1.2, 0.9 * longEdge / 4032))

        // Squared response. A linear slider spends its first tenth crossing the
        // entire range between invisible and obvious; squaring gives the low end -
        // where film grain actually lives - room to be adjusted.
        // Cubed, not squared. Reported as overwhelming at five percent - which it
        // was, because the fallback path ignored the easing altogether. A cube keeps
        // the bottom of the slider genuinely subtle, which is where film grain lives.
        let eased = min(max(amount, 0), 1)
        let strength = eased * eased * eased * 0.30
        let extent = image.extent

        let output = kernel.apply(
            extent: extent,
            roiCallback: { _, rect in rect },
            arguments: [image, strength, grainSize, Float(0.34)]
        )
        return output ?? addGrainComposite(image, amount: amount)
    }

    /// Film grain, built from the three properties that separate it from an
    /// overlay: several grain sizes at once, colour that is not uniform across
    /// the channels, and a density that follows exposure.
    ///
    /// The earlier version failed on the first two. It collapsed the noise to
    /// monochrome and used a single clump size, which is precisely a grey texture
    /// laid on top whose only variable is opacity.
    ///
    /// **Two octaves.** Real emulsion has fine and coarse crystals mixed together.
    /// One scale reads as a repeating screen; summing a fine layer and a coarser,
    /// independently sampled one gives the irregular clumping the eye recognises.
    ///
    /// **Chromatic decorrelation.** Colour film carries three dye layers, each
    /// with its own grain, so the speckle is never neutral. `CIRandomGenerator`
    /// already emits independent R, G and B - the previous code threw that away.
    /// Here a partial mix is kept: mostly luminance, with enough colour to stop it
    /// looking like a grey screen. Fully chromatic would read as digital chroma
    /// noise instead, which is the opposite mistake.
    private func addGrainComposite(_ image: CIImage, amount: Float) -> CIImage {
        guard amount > 0.001,
              let noise = CIFilter(name: "CIRandomGenerator")?.outputImage
        else { return image }

        let strength = CGFloat(min(max(amount, 0), 1))

        // Clump sizes track the frame, not the pixel grid, so a 48 MP file and a
        // 12 MP one carry the same apparent stock.
        let longEdge = max(image.extent.width, image.extent.height)
        let scale = max(1.0, longEdge / 4032)

        // Split the amplitude between the two octaves. Each is biased to 0.25 so
        // their sum lands centred on mid grey, where soft light is a no-op.
        let fineAmp = strength * 0.42
        let coarseAmp = strength * 0.30

        let fine = octave(noise, amplitude: fineAmp, clump: 2.0 * scale,
                          blur: 0.7 * scale, offset: 0)
        let coarse = octave(noise, amplitude: coarseAmp, clump: 5.5 * scale,
                            blur: 1.9 * scale, offset: 617)

        let grain = fine
            .applyingFilter("CIAdditionCompositing",
                            parameters: [kCIInputBackgroundImageKey: coarse])
            .cropped(to: image.extent)

        let grained = grain.applyingFilter("CISoftLightBlendMode", parameters: [
            kCIInputBackgroundImageKey: image,
        ])

        // Density response: grain lives in exposed silver, so it peaks in the
        // midtones and vanishes toward clear film and toward saturation.
        let luma = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
        let shaped = luma.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0.00, y: 0.00),
            "inputPoint1": CIVector(x: 0.20, y: 0.72),
            "inputPoint2": CIVector(x: 0.50, y: 1.00),
            "inputPoint3": CIVector(x: 0.80, y: 0.72),
            "inputPoint4": CIVector(x: 1.00, y: 0.06),
        ])
        let mask = shaped.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 1, y: 0, z: 0, w: 0),
        ])

        return grained.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: mask,
        ]).cropped(to: image.extent)
    }

    /// One grain layer: sampled, tinted, enlarged and softened.
    ///
    /// `offset` shifts the sampling window so two octaves drawn from the same
    /// generator do not sit on top of each other and cancel into a single scale.
    private func octave(_ noise: CIImage,
                        amplitude: CGFloat,
                        clump: CGFloat,
                        blur: CGFloat,
                        offset: CGFloat) -> CIImage {
        // Chromatic mix. `chroma` is how much of each channel stays its own; the
        // remainder is shared, which is the luminance part. 0 would be a grey
        // overlay, 1 would be digital colour noise.
        let chroma: CGFloat = 0.34
        let shared = (1 - chroma) / 3
        let own = shared + chroma

        let tinted = noise
            .transformed(by: CGAffineTransform(translationX: offset, y: offset))
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: amplitude * own, y: amplitude * shared,
                                         z: amplitude * shared, w: 0),
                "inputGVector": CIVector(x: amplitude * shared, y: amplitude * own,
                                         z: amplitude * shared, w: 0),
                "inputBVector": CIVector(x: amplitude * shared, y: amplitude * shared,
                                         z: amplitude * own, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                // Half of mid grey each, so the two octaves sum to mid grey.
                "inputBiasVector": CIVector(x: 0.25 - amplitude / 2,
                                            y: 0.25 - amplitude / 2,
                                            z: 0.25 - amplitude / 2,
                                            w: 0.5),
            ])

        return tinted
            .transformed(by: CGAffineTransform(scaleX: clump, y: clump))
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blur])
    }

    // MARK: - Output

    /// Spelled out via `rawValue` rather than `kCG… as CIImageRepresentationOption`:
    /// the direct coercion goes CFString -> String -> typed-enum struct, which the
    /// compiler is entitled to reject. This form always builds.
    private static func quality(_ value: CGFloat) -> [CIImageRepresentationOption: Any] {
        [CIImageRepresentationOption(
            rawValue: kCGImageDestinationLossyCompressionQuality as String
        ): value]
    }

    /// Mean and spread of an image's luminance.
    ///
    /// The spread is the number that matters for "flat" and the mean is the one
    /// that does not - a fact learned the hard way. An image with no contrast has
    /// its values crowded toward the middle, which can leave the mean anywhere at
    /// all while the standard deviation collapses. Measuring brightness to answer
    /// a question about contrast produced a reading that moved the wrong way and
    /// nearly sent the fix in the wrong direction.
    ///
    /// Variance from the difference of means: E[L²] - E[L]². The squared image
    /// comes from multiplying the luminance by itself, which is what a multiply
    /// blend against itself does.
    func tonalSpread(of image: CIImage) -> (mean: Float, deviation: Float)? {
        let luma = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ]).applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        // Cropped back, and this is not tidiness. A colour matrix carrying a
        // non-zero bias turns transparent black into a colour, so Core Image marks
        // its output as infinitely large - the image now "exists" everywhere. The
        // averaging filter quite reasonably refuses an infinite region, returned
        // nothing, and the whole measurement silently produced no line at all.
        ]).cropped(to: image.extent)

        let squared = luma
            .applyingFilter("CIMultiplyBlendMode",
                            parameters: [kCIInputBackgroundImageKey: luma])
            .cropped(to: image.extent)

        guard let first = meanColour(of: luma),
              let second = meanColour(of: squared) else { return nil }

        let mean = first.r
        let variance = max(second.r - mean * mean, 0)
        return (mean, sqrt(variance))
    }

    /// Counts of each channel across the tonal range.
    ///
    /// Computed on a deliberately small copy. A histogram describes a
    /// *distribution*, and a distribution does not change when you sample it more
    /// finely - reading 48 million pixels to draw sixty-four bars would cost a
    /// hundred times more for an identical picture.
    ///
    /// This does a GPU-to-CPU readback, which stalls whichever thread calls it.
    /// That is why the caller throttles rather than running it per frame.
    func histogram(of image: CIImage, buckets: Int = 64) -> HistogramData? {
        let extent = image.extent
        guard extent.width > 1, extent.height > 1, !extent.isInfinite else { return nil }

        let scale = min(1, 200 / max(extent.width, extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let area = small.extent

        guard let output = CIFilter(name: "CIAreaHistogram", parameters: [
            kCIInputImageKey: small,
            kCIInputExtentKey: CIVector(cgRect: area),
            "inputCount": buckets,
            "inputScale": 1.0,
        ])?.outputImage else { return nil }

        var raw = [Float](repeating: 0, count: buckets * 4)
        raw.withUnsafeMutableBytes { pointer in
            offscreenContext.render(output,
                             toBitmap: pointer.baseAddress!,
                             rowBytes: buckets * 16,
                             bounds: CGRect(x: 0, y: 0, width: buckets, height: 1),
                             format: .RGBAf,
                             colorSpace: nil)
        }

        var red = [Float](repeating: 0, count: buckets)
        var green = red
        var blue = red
        for i in 0..<buckets {
            red[i] = raw[i * 4]
            green[i] = raw[i * 4 + 1]
            blue[i] = raw[i * 4 + 2]
        }

        // Normalised against the tallest bar of any channel, so the three stay
        // comparable to each other rather than each filling the box.
        let peak = max(red.max() ?? 0, max(green.max() ?? 0, blue.max() ?? 0))
        guard peak > 0 else { return nil }
        return HistogramData(red: red.map { $0 / peak },
                             green: green.map { $0 / peak },
                             blue: blue.map { $0 / peak })
    }

    /// A small bitmap for the gallery strip.
    ///
    /// Rendered once and kept as a `UIImage` rather than holding the full-resolution
    /// `CIImage`: a 48 MP frame retained per shot is how the app used to run itself
    /// out of memory.
    /// A small copy of a camera frame that owns its own pixels.
    ///
    /// `CIImage(cvPixelBuffer:)` does not copy - it keeps the buffer alive, and so
    /// does every image derived from it. Those buffers come from a pool that
    /// AVFoundation refills to keep the stream running, and a pool is small. Setting
    /// one aside to feed the look cards quietly removed it from circulation for as
    /// long as the app ran, which is the kind of shortage that shows up as dropped
    /// frames rather than as an error.
    ///
    /// Rendering it once, tiny, cuts the tie: what comes back is 120 px of our own
    /// memory with no camera buffer behind it. Sixteen bits per channel because the
    /// eight look transforms are applied *after* this point, and eight bits would
    /// band under them.
    func detachedFrame(from image: CIImage, width: CGFloat = 120) -> CIImage? {
        let scale = width / max(image.extent.width, 1)
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = offscreenContext.createCGImage(
            small,
            from: small.extent,
            format: .RGBA16,
            colorSpace: RenderPipeline.workingColorSpace
        ) else { return nil }
        return CIImage(cgImage: cg)
    }

    func thumbnail(from image: CIImage, maxEdge: CGFloat = 400) -> UIImage? {
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return nil }
        let scale = min(1, maxEdge / max(extent.width, extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = offscreenContext.createCGImage(small,
                                               from: small.extent,
                                               format: .RGBA8,
                                               colorSpace: RenderPipeline.workingColorSpace)
        else { return nil }
        return UIImage(cgImage: cg)
    }

    func jpegData(from image: CIImage, quality: CGFloat = 0.95) -> Data? {
        ciContext.jpegRepresentation(
            of: image,
            colorSpace: RenderPipeline.workingColorSpace,
            options: RenderPipeline.quality(quality)
        )
    }

    func heifData(from image: CIImage, quality: CGFloat = 0.9) -> Data? {
        ciContext.heifRepresentation(
            of: image,
            format: .RGBA8,
            colorSpace: RenderPipeline.workingColorSpace,
            options: RenderPipeline.quality(quality)
        )
    }
}
