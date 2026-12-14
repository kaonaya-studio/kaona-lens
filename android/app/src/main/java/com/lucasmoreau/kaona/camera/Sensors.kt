package com.lucasmoreau.kaona.camera

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Looper
import androidx.core.content.ContextCompat
import com.lucasmoreau.kaona.app.Diagnostics
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlin.math.abs
import kotlin.math.atan2

/**
 * Where the photographs are taken. Listens only while the camera is on
 * screen, and keeps the last fix; a fix older than two minutes is not offered,
 * since a stale place is worse than none.
 */
class LocationProvider(private val context: Context) : LocationListener {
    private val manager = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    private var last: Location? = null
    private var listening = false

    val current: Location?
        get() = last?.takeIf { System.currentTimeMillis() - it.time < 120_000 }

    val isAllowed: Boolean
        get() = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED ||
            ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED

    @SuppressLint("MissingPermission")
    fun start() {
        if (listening || !isAllowed) return
        listening = true
        for (provider in listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)) {
            if (!manager.isProviderEnabled(provider)) continue
            runCatching {
                manager.getLastKnownLocation(provider)?.let(::offer)
                manager.requestLocationUpdates(provider, 5_000L, 5f, this, Looper.getMainLooper())
            }.onFailure { Diagnostics.log("location: $provider - ${it.message}") }
        }
    }

    fun stop() {
        if (!listening) return
        listening = false
        manager.removeUpdates(this)
    }

    private fun offer(location: Location) {
        val previous = last
        if (previous == null || location.time >= previous.time || location.accuracy < previous.accuracy) last = location
    }

    override fun onLocationChanged(location: Location) = offer(location)
}

/**
 * The phone's roll, for the level: zero when the horizon is level in a
 * portrait frame. Published about fifteen times a second.
 */
class LevelSensor(context: Context) : SensorEventListener {
    private val manager = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val gravity = manager.getDefaultSensor(Sensor.TYPE_GRAVITY)
        ?: manager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
    private val state = MutableStateFlow<Float?>(null)
    /** Degrees, positive clockwise; null when the phone has no such sensor. */
    val roll: StateFlow<Float?> get() = state
    private val facingState = MutableStateFlow(0)
    /**
     * Which way up the phone is held: 0 upright, 90 turned clockwise, -90
     * anticlockwise - for the controls, which turn in place to read the right
     * way up while the screen holds still, as in the iPhone's camera.
     */
    val facing: StateFlow<Int> get() = facingState
    private var lastPublished = 0L

    val isAvailable get() = gravity != null

    fun start() {
        gravity?.let { manager.registerListener(this, it, SensorManager.SENSOR_DELAY_UI) }
    }

    fun stop() = manager.unregisterListener(this)

    override fun onSensorChanged(event: SensorEvent) {
        val now = System.nanoTime()
        if (now - lastPublished < 66_000_000L) return
        lastPublished = now
        // The sensor reports the push that holds the phone up, the opposite of
        // gravity; the iPhone's arithmetic, ported here, is in gravity's own
        // direction - hence the signs.
        val x = event.values[0]
        val y = event.values[1]
        val z = event.values[2]
        val gx = -x / SensorManager.GRAVITY_EARTH
        val gy = -y / SensorManager.GRAVITY_EARTH
        val gz = -z / SensorManager.GRAVITY_EARTH
        // With a margin either way, so a phone held near the diagonal does not
        // flip its controls back and forth. Lying flat says nothing about which
        // way up it is, so the last answer stands.
        if (abs(gz) < 0.8f) {
            val next = when {
                gx > 0.75f -> 90
                gx < -0.75f -> -90
                -gy > 0.75f -> 0
                else -> facingState.value
            }
            if (next != facingState.value) facingState.value = next
        }
        // Flat on a table the roll means nothing.
        if (abs(x) + abs(y) < 2f) {
            state.value = null
            return
        }
        // Portrait: gravity points down the screen, so x against -y is the roll.
        state.value = Math.toDegrees(atan2(gx.toDouble(), -gy.toDouble())).toFloat()
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
}
