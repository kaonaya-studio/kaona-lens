package com.lucasmoreau.kaona

import android.net.Uri
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * What another app handed Kaona: a photograph shared to it, or opened with it
 * to edit. Taken by the interface, which opens the editor and clears it.
 */
object Incoming {
    val photo = MutableStateFlow<Uri?>(null)
}
