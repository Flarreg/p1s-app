package com.printdeck.android

import com.printdeck.android.model.Format
import org.junit.Assert.assertEquals
import org.junit.Test

class FormatTest {
    @Test fun temperaturesInFahrenheitByDefaultWording() {
        assertEquals("428°F", Format.temp(220f, fahrenheit = true))
        assertEquals("220°C", Format.temp(220f, fahrenheit = false))
        assertEquals("–", Format.temp(null, fahrenheit = true))
        assertEquals("77°F / 131°F", Format.tempWithTarget(25f, 55f, fahrenheit = true))
        assertEquals("77°F", Format.tempWithTarget(25f, 0f, fahrenheit = true))
    }

    @Test fun durations() {
        assertEquals("45 min", Format.duration(45u))
        assertEquals("2 h", Format.duration(120u))
        assertEquals("1 h 5 min", Format.duration(65u))
        assertEquals("–", Format.duration(null))
    }

    @Test fun wifiAndHumidity() {
        assertEquals("Strong · −48 dBm", Format.wifi("-48dBm"))
        assertEquals("Weak · −75 dBm", Format.wifi("-75dBm"))
        assertEquals("Wet", Format.humidity(1))
        assertEquals("Dry", Format.humidity(5))
    }

    @Test fun colours() {
        assertEquals(0xFF00B043.toInt(), Format.color("#00B043"))
        assertEquals(0xFF00B043.toInt(), Format.color("00B043FF"))
        assertEquals(null, Format.color("xyz"))
    }

    @Test fun badNumbersDontCrash() {
        assertEquals(0L, Format.whole(Float.NaN))
        assertEquals("32°F", Format.temp(0f, fahrenheit = true))
    }
}
