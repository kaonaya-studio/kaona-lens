package com.lucasmoreau.kaona.app

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaActionSound
import android.media.SoundPool
import android.os.Build
import com.lucasmoreau.kaona.R

/**
 * The interface sounds of the Kaona suite (Kaona Kit 1.3.0, the same WAVs since
 * 1.0.0) - the iPhone's KaonaSounds. DROP is a photograph made a favourite;
 * CLICK, NOTIFY and OPEN are only heard when their type is switched back on in
 * Settings.
 *
 * res/raw/kaona_*.wav are the kit's own files, byte for byte (the kit is kept,
 * untouched, in vendor/kaona-kit/1.3.0 at the repository's root; only the
 * names change, since res/raw allows no hyphen). They already carry the kit's
 * volume and each sound's own level, so they play at 1.
 *
 * Played as sonification: on the system's volume, so a phone on silent or
 * vibrate stays silent, and never over the music someone is listening to.
 */
object KaonaSounds {
    /** Each sound and its type, as `groupe` in the kit's sons.json. */
    enum class Sound(val res: Int, val group: Group) {
        SHUTTER(R.raw.kaona_shutter, Group.WINDOWS), DONE(R.raw.kaona_done, Group.FEEDBACK),
        CANCEL(R.raw.kaona_cancel, Group.FEEDBACK), TOGGLE_ON(R.raw.kaona_toggle_on, Group.TOGGLES),
        TOGGLE_OFF(R.raw.kaona_toggle_off, Group.TOGGLES), ERROR(R.raw.kaona_error, Group.FEEDBACK),
        DROP(R.raw.kaona_drop, Group.WINDOWS), CLICK(R.raw.kaona_click, Group.CLICK),
        NOTIFY(R.raw.kaona_notify, Group.NOTIFY), OPEN(R.raw.kaona_open, Group.WINDOWS),
    }

    /**
     * The sound types of Kaona Kit 1.3.0 that a phone has - every one but
     * hover, which needs a pointer. `id` is the kit's, stored as it is; `label`
     * the suite's English (fiche 35); `sample` is played when the type is
     * switched back on, the first sound of the type, as the kit's settings
     * block does.
     */
    enum class Group(val id: String, val label: String) {
        CLICK("click", "Clicks"), TOGGLES("toggles", "Switches on / off"),
        NOTIFY("notify", "Notifications and messages"), FEEDBACK("feedback", "Done, copy, cancel, error"),
        WINDOWS("windows", "Windows, drops, capture");

        val sample: Sound get() = when (this) {
            CLICK -> Sound.CLICK; TOGGLES -> Sound.TOGGLE_ON; NOTIFY -> Sound.NOTIFY
            FEEDBACK -> Sound.DONE; WINDOWS -> Sound.OPEN
        }
    }

    /** The suite's key, the same as the web kit's `localStorage['kaona:sons']`. */
    const val KEY = "kaona:sons"

    /**
     * The types switched off: the web kit's `localStorage['kaona:sons:off']`,
     * the same key and the same JSON array. Kept when every sound is switched
     * off, so switching them back on finds the types as they were; ids this
     * app does not know are kept too.
     */
    const val MUTED_KEY = "kaona:sons:off"

    val mutedGroups: List<String>
        get() = runCatching {
            val array = org.json.JSONArray(Prefs.mutedSoundGroups)
            List(array.length()) { array.getString(it) }
        }.getOrDefault(emptyList())

    fun isMuted(group: Group) = group.id in mutedGroups

    fun setMuted(group: Group, muted: Boolean) {
        val list = mutedGroups.filter { it != group.id } + (if (muted) listOf(group.id) else emptyList())
        Prefs.mutedSoundGroups = org.json.JSONArray(list).toString()
    }

    /** Whether this sound would be heard: every sound on, and its type too. */
    fun plays(sound: Sound) = isOn && !isMuted(sound.group)

    private var pool: SoundPool? = null
    private val ids = HashMap<Sound, Int>()

    /**
     * False while the camera holds the microphone: a sound played then would be
     * heard in the clip. Set by the camera.
     */
    @Volatile var isAllowed: () -> Boolean = { true }

    val isOn: Boolean get() = Prefs.sounds != "off"

    fun init(context: Context) {
        if (pool != null) return
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        val made = SoundPool.Builder().setMaxStreams(3).setAudioAttributes(attributes).build()
        for (sound in Sound.entries) ids[sound] = made.load(context, sound.res, 1)
        pool = made
    }

    fun play(sound: Sound) {
        if (!plays(sound) || !isAllowed()) return
        val id = ids[sound] ?: return
        pool?.play(id, 1f, 1f, 0, 0, 1f)
    }

    private val system by lazy { MediaActionSound().apply { load(MediaActionSound.SHUTTER_CLICK) } }

    /**
     * The shutter, at the moment the frame is taken. Where the law requires a
     * camera to sound (Japan, Korea - MediaActionSound.mustPlayShutterSound),
     * the system's own shutter plays whatever the Sounds switches say: the kit's
     * goes through the system volume, which a phone on silent turns down.
     */
    fun shutter() {
        if (Build.VERSION.SDK_INT >= 33 && MediaActionSound.mustPlayShutterSound()) {
            system.play(MediaActionSound.SHUTTER_CLICK)
        } else {
            play(Sound.SHUTTER)
        }
    }
}
