package com.lucasmoreau.kaona.app

import android.app.Application
import com.lucasmoreau.kaona.photos.ShotStore
import com.lucasmoreau.kaona.render.LookRepository

/** The app: settings, the log, the looks and the gallery's store, set up once. */
class KaonaApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Prefs.init(this)
        Diagnostics.init(this)
        Diagnostics.startRun()
        AppLanguage.applyAtLaunch()
        L.init(this)
        Haptics.init(this)
        KaonaSounds.init(this)
        LookRepository.init(this)
        ShotStore.init(this)
        com.lucasmoreau.kaona.store.Store.init(this)
        // Kaona ID, for those who signed in: without a session this does nothing.
        com.lucasmoreau.kaona.account.KaonaAccount.init(this)
        // The map's tiles: cached in the app's own storage, and asked for under
        // a stable name of the app's own with a way to reach its maker, as
        // OpenStreetMap's tile usage policy requires.
        org.osmdroid.config.Configuration.getInstance().apply {
            userAgentValue = "Kaona/${com.lucasmoreau.kaona.BuildConfig.VERSION_NAME} (Android; +https://lucasmoreau.fr/kaona)"
            osmdroidBasePath = java.io.File(cacheDir, "osmdroid")
            osmdroidTileCache = java.io.File(cacheDir, "osmdroid/tiles")
        }
    }
}
