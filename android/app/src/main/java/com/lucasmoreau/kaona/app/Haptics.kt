package com.lucasmoreau.kaona.app

import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager

/**
 * Touch feedback for the controls that have no other confirmation - the
 * iPhone's Haptics. A physical camera answers every input with a click; a
 * glass one has to be told to, and the places that need it are where the eye
 * is on the subject rather than on the screen: the shutter, a lens change, a
 * timer running down. Sent as touch feedback, so the phone's own setting for
 * it is obeyed.
 */
object Haptics {
    private var vibrator: Vibrator? = null

    fun init(context: Context) {
        vibrator = if (Build.VERSION.SDK_INT >= 31) {
            context.getSystemService(VibratorManager::class.java)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Vibrator::class.java)
        }
    }

    /**
     * The shutter, and the moment a timer fires it. A light click, as Kaona Kit
     * asks for Kaona Lens's shutter: the sound carries the moment, the tap only
     * marks it.
     */
    fun shutter() = play(VibrationEffect.EFFECT_CLICK)

    /** A choice made - a lens, a mode, a chip. */
    fun selection() = play(VibrationEffect.EFFECT_CLICK)

    /** A light touch: a timer's second, a recording started or stopped. */
    fun tick() = play(VibrationEffect.EFFECT_TICK)

    /** One notch on a dial. */
    fun detent() = play(VibrationEffect.EFFECT_TICK)

    /** The notch that matters more than the others - zero compensation. */
    fun homeDetent() = play(VibrationEffect.EFFECT_CLICK)

    private fun play(effect: Int) {
        val vibrator = vibrator?.takeIf { it.hasVibrator() } ?: return
        runCatching {
            val predefined = VibrationEffect.createPredefined(effect)
            if (Build.VERSION.SDK_INT >= 33) {
                vibrator.vibrate(predefined, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_TOUCH))
            } else {
                @Suppress("DEPRECATION")
                vibrator.vibrate(predefined, AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION).build())
            }
        }
    }
}
