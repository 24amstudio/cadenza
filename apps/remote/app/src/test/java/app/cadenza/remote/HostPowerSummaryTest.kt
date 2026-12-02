package app.cadenza.remote

import app.cadenza.remote.model.hostPowerSummary
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class HostPowerSummaryTest {
    @Test
    fun batteryAndThermalPressureAreShownTogether() {
        assertEquals("84% battery · Thermal pressure Fair", hostPowerSummary(84, false, "fair"))
        assertEquals("60% charging · Thermal pressure Nominal", hostPowerSummary(60, true, "nominal"))
    }

    @Test
    fun aHostWithoutABatteryShowsOnlyItsThermalPressure() {
        assertEquals("Thermal pressure Serious", hostPowerSummary(null, false, "serious"))
    }

    @Test
    fun nothingKnownShowsNothing() {
        assertNull(hostPowerSummary(null, false, null))
    }
}
