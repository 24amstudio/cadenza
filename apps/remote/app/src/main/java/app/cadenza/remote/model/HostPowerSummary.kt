package app.cadenza.remote.model

internal fun hostPowerSummary(
    batteryPercent: Int?,
    charging: Boolean,
    thermal: String?,
): String? {
    val parts =
        buildList {
            batteryPercent?.let { add(if (charging) "$it% charging" else "$it% battery") }
            thermal?.let { add("Thermal pressure ${thermalLabel(it)}") }
        }
    return parts.takeIf { it.isNotEmpty() }?.joinToString(" · ")
}

private fun thermalLabel(level: String): String =
    when (level) {
        "fair" -> "Fair"
        "serious" -> "Serious"
        "critical" -> "Critical"
        else -> "Nominal"
    }
