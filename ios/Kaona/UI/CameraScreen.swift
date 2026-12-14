import AVKit
import CoreImage
import PhotosUI
import SwiftUI

struct CameraScreen: View {
    @StateObject var model: CameraViewModel
    @State var shutterFlash = false
    @State var showsPanel = false
    /// The photograph flying to the gallery button, and where that button is.
    @State var flightID: String?
    @State var thumbnailFrame: CGRect = .zero
    /// The kit's HUD over the viewfinder. Kept in @State as a plain reference,
    /// not observed here: a dial that moves redraws the HUD, not this screen.
    @State var hud = KaonaHUDCenter()
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var showsPresetManager = false
    @State var showsPresetManagerFromGallery = false
    /// Choosing photographs in the gallery, to give them one look together.
    @State var selecting = false
    @State var batchSelection: Set<String> = []
    @State var showsBatchSheet = false
    @State var showsNightPicker = false
    @State var manualDial: ManualDial = .shutter
    @State var showsGallery = false
    @State var focusPoint: CGPoint?
    @State var focusScale: CGFloat = 1.3
    @State var focusOpacity: Double = 0
    @State var selectedShot: CameraViewModel.Shot?
    @State var showsSettings = false
    @State var showsBugReport = false
    /// A Kaona pairing code read in the viewfinder, waiting to be confirmed.
    @State var pairingRequest: PairingRequest?
    @State var importItem: PhotosPickerItem?
    @State var importedPhoto: ImportedPhoto?
    @State var pinchBase: CGFloat?
    @State var showsLUTImporter = false
    @State var lutError: String?
    @State var showsRecipeNamer = false
    @State var recipeName = ""
    @State var recipeToDelete: Recipe?
    @ObservedObject var store = Store.shared
    /// Lumière Pro, from the look strip; and from the gallery, which is itself a
    /// sheet and so needs its own.
    @State var showsPro = false
    /// Read so that the whole screen redraws when the language changes - texts
    /// made in code with String(localized:) included, which SwiftUI would not
    /// otherwise know depend on it.
    @Environment(\.locale) var locale
    @State var showsProFromGallery = false
    /// The map of every photograph, from the gallery; and the one chosen there,
    /// opened once the map has gone.
    @State var showsPhotoMap = false
    @State var mapPick: CameraViewModel.Shot?

    init(pipeline: RenderPipeline) {
        _model = StateObject(wrappedValue: CameraViewModel(pipeline: pipeline))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if model.isVideoMode {
                videoLayout
            } else {
            VStack(spacing: 0) {
                // Margins cut to what the measurement asked for: the first layout
                // pass after the move came out at 431 of 440 points wide, thirteen
                // points of height short of a preview that touches both edges.
                topBar
                    .padding(.horizontal, 18)
                    .padding(.bottom, 4)

                previewFrame
                    // At the top of the viewfinder: the thumb on a dial is at
                    // the bottom, and so are the panel and the shutter.
                    .overlay(alignment: .top) {
                        KaonaHUD(center: hud).padding(.top, 14)
                    }

                infoRow
                    .padding(.horizontal, 18)
                    .padding(.top, 8)

                exposureRow
                    .padding(.horizontal, 18)
                    .padding(.top, 6)

                lensRow
                    .padding(.top, 6)

                Spacer(minLength: 2)

                bottomBar
                    .padding(.horizontal, 28)
                    .padding(.bottom, 4)
            }
            }

            // Laid over the interface rather than inserted into it.
            //
            // This sat in the main stack, between the viewfinder and the bottom bar,
            // and that stack has eight points of slack on a full screen. Adding a
            // hundred and ten to it pushed the bar off the bottom or clipped the
            // strip itself, so the durations could not be chosen at all - which is
            // why two rounds of testing produced ordinary photographs and no stacks,
            // and why neither log had anything in it to explain the absence.
            if showsNightPicker {
                ZStack(alignment: .bottom) {
                    // A scrim, for the same two reasons the mode sheet has one: the
                    // strip sits directly over the lens selector, and at 82% opacity
                    // the 0.5x/1x/2x/5x read straight through it as if they were
                    // part of the control. It also gives a way back out - the strip
                    // covers what would otherwise be tapped to dismiss it.
                    Color.black.opacity(0.45)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.16)) { showsNightPicker = false }
                        }

                    nightPicker
                        .padding(.bottom, 108)
                }
                .transition(.opacity)
            }

            if showsPanel {
                panel
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task {
                        // The camera holds nothing back for this view unless the
                        // view is actually on screen.
                        model.controller.wantsLookCards = true
                        defer { model.controller.wantsLookCards = false }

                        // Rendered once, from a fixed picture - see
                        // refreshLookPreviews. The loop only waits for a first
                        // viewfinder frame when there is no photograph to use yet,
                        // and ends as soon as the cards exist.
                        while !Task.isCancelled && model.lookPreviews.isEmpty {
                            model.refreshLookPreviews()
                            try? await Task.sleep(for: .milliseconds(300))
                        }
                        model.refreshLookPreviews()
                    }
            }

            if shutterFlash {
                Color.white.ignoresSafeArea().transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        // The screen must not sleep during a take. iOS dims and then locks an idle
        // device, and locking tears down the capture session - so a long static
        // shot, the kind most likely to be left running, is exactly the one that
        // would have been cut off partway through by the phone deciding nobody was
        // there.
        .onChange(of: model.controller.isRecording) { _, recording in
            UIApplication.shared.isIdleTimerDisabled = recording
        }
        // Volume buttons and the Camera Control both arrive here. A camera you
        // have to tap on glass to fire is a camera you cannot hold steady.
        .onCameraCaptureEvent { event in
            if event.phase == .ended { model.shutter() }
        }
        .onAppear {
            Haptics.prepare()
            KaonaSounds.prepare()
            model.controller.start()
            model.level.start()
            model.location.start()
            model.importDropFolder()
            #if DEBUG
            runDemo()
            #endif
        }
        .onDisappear {
            model.controller.stop()
            model.level.stop()
            model.location.stop()
        }
        // The camera rests while something covers it.
        .onChange(of: isAway) { _, away in model.controller.setPaused(away) }
        .sheet(isPresented: $showsGallery) {
            gallery.task {
                model.refreshHistory()
                #if DEBUG
                await runDemoInGallery()
                #endif
            }
        }
        .sheet(isPresented: $showsPresetManager) {
            NavigationStack {
                PresetManager(model: model)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Done") { showsPresetManager = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showsSettings) {
            SettingsView(diagnostics: model.diagnostics, model: model)
        }
        .sheet(isPresented: $showsBugReport) { BugReportView() }
        .sheet(isPresented: $showsPro) { ProView() }
        .sheet(item: $pairingRequest) { PairingSheet(request: $0) }

        .overlay(alignment: .top) { toast }
        .overlay(alignment: .top) {
            if !model.isVideoMode, let code = model.controller.detectedCode {
                qrButton(code)
                    .padding(.top, 70)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.controller.detectedCode)
        .environment(\.locale, locale)
    }


    /// Whether the viewfinder is hidden behind a sheet or a full-screen editor.
    var isAway: Bool {
        showsGallery || showsPresetManager || showsSettings || showsBugReport || showsPro
            || pairingRequest != nil
            || selectedShot != nil || importedPhoto != nil
    }

    /// The QR code in view, as a button: where it leads, and a tap to go there.
    func qrButton(_ code: String) -> some View {
        let link = CameraController.link(in: code)
        // Another Kaona app asking to be signed in: its own button, which opens
        // a confirmation - never a browser, and never without being tapped.
        let pairing = KaonaAccount.pairingCode(in: code)
        return Button {
            if let pairing {
                pairingRequest = PairingRequest(code: pairing)
            } else if let link {
                Diagnostics.log("qr: opening \(link.host ?? "link") in the browser")
                UIApplication.shared.open(link)
            } else {
                UIPasteboard.general.string = code
                model.toast = String(localized: "Copied")
            }
        } label: {
            HStack(spacing: 8) {
                if pairing != nil {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                    Text("Sign in with Kaona ID")
                } else {
                    Image(systemName: link == nil ? "doc.on.doc" : "qrcode")
                    Text(link.map { $0.host ?? $0.absoluteString } ?? code)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if link != nil { Image(systemName: "arrow.up.right") }
                }
            }
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.yellow, in: Capsule())
            .foregroundStyle(.black)
            .frame(maxWidth: 320)
        }
        .buttonStyle(.plain)
    }
}
