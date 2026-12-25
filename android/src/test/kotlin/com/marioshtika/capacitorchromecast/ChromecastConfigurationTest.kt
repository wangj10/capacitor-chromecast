package com.marioshtika.capacitorchromecast

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ChromecastConfigurationTest {
    @Test
    fun normalizesValidReceiverApplicationIds() {
        assertEquals("CC1AD845", ChromecastConfiguration.normalizeReceiverApplicationId(" cc1ad845 "))
    }

    @Test
    fun rejectsInvalidReceiverApplicationIds() {
        assertNull(ChromecastConfiguration.normalizeReceiverApplicationId("invalid"))
    }

    @Test
    fun nullReceiverApplicationIdNormalizesToNullSoCallersFallBackToDefault() {
        // The empty-ID fallback to Google's default media receiver happens at
        // the call site (initialize/resolveReceiverApplicationIdForUse), so a
        // null input must stay null here instead of sneaking in a default.
        assertNull(ChromecastConfiguration.normalizeReceiverApplicationId(null))
        assertNull(ChromecastConfiguration.normalizeReceiverApplicationId("   "))
    }

    @Test
    fun defaultReceiverApplicationIdIsGoogleDefaultMediaReceiver() {
        assertEquals("CC1AD845", ChromecastConfiguration.DEFAULT_RECEIVER_APPLICATION_ID)
    }
}
