package app.cadenza.remote.network

import android.content.Context
import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import kotlin.random.Random

/** Keeps both authenticated paths alive and routes bulk frames to BLE when available. */
class HybridConnection(
    context: Context,
    host: String,
    port: Int,
    opened: () -> Unit,
    received: (JSONObject) -> Unit,
    closed: (String) -> Unit,
    // The Host's hardware address from its pairing. A sleeping Host answers no LAN connection, so it is woken from here.
    private val wakeMac: String? = null,
) : RemoteConnection {
    private val onOpened = opened
    private val onReceived = received

    @Volatile private var lanReady = false

    @Volatile private var bleReady = false

    @Volatile private var stopped = false

    @Volatile private var bleRetries = 0

    // Set once Bluetooth has given up on its current attempt. A lost Wi-Fi path then starts a new Bluetooth attempt,
    // and the session ends only if that attempt fails too. While Bluetooth is still trying, the session carries on.
    @Volatile private var bleFinished = false

    @Volatile private var lanRetries = 0
    private val timers = Handler(Looper.getMainLooper())
    private val router = HybridFrameRouter()
    private val lan =
        HostConnection(host, port, ::lanOpened, { receive(HybridLeg.LAN, it) }) {
            lanReady = false
            router.closed(HybridLeg.LAN)
            wakeHostOnce()
            if (!bleReady && bleFinished) {
                bleRetries = 0
                connectBluetooth()
            }
            retryLanLater()
        }
    private val ble =
        BleConnection(context, ::bleOpened, { receive(HybridLeg.BLE, it) }) {
            bleReady = false
            router.closed(HybridLeg.BLE)
            bleFinished = true
            if (!lanReady) closed(it) else retryBleLater()
        }

    // Wi-Fi may come back while Bluetooth carries the session, so the LAN path is tried again, with a growing pause.
    private fun retryLanLater() {
        if (stopped) return
        val delay = minOf(LAN_RETRY_CEILING_MS, LAN_RETRY_FLOOR_MS shl minOf(lanRetries, 4))
        lanRetries += 1
        timers.postDelayed({ if (!stopped && !lanReady) lan.connect() }, delay)
    }

    private val bleRetry = Runnable { if (!stopped && lanReady && !bleReady) connectBluetooth() }

    // The LAN path carries the session while Bluetooth is down, so a lost link is retried quietly and only a few times.
    // Each retry scans for a few seconds, which is not worth repeating on a Host that has Bluetooth off.
    private fun retryBleLater() {
        if (stopped || bleRetries >= BleLinkPolicy.BACKGROUND_RETRIES) return
        val delay = BleLinkPolicy.backgroundRetryDelayMs(++bleRetries, Random.nextDouble())
        timers.postDelayed(bleRetry, delay)
    }

    private fun connectBluetooth() {
        if (stopped) return
        timers.removeCallbacks(bleRetry)
        bleFinished = false
        ble.connect()
    }

    // Wake-on-LAN is sent once per LAN outage, and only while Bluetooth is not carrying the session. It runs off the
    // main thread, and Bluetooth keeps trying in the meantime.
    private var wakeSent = false

    private fun wakeHostOnce() {
        val mac = wakeMac ?: return
        if (wakeSent || bleReady) return
        wakeSent = true
        kotlin.concurrent.thread(name = "cadenza-wake-on-lan", isDaemon = true) { WakeOnLan.send(mac) }
    }

    // Reopened paths resend their stored handshake. Calling onOpened as well could send a duplicate handshake on that socket.
    private fun lanOpened() {
        lanReady = true
        wakeSent = false
        lanRetries = 0
        val result = router.opened(HybridLeg.LAN)
        dispatch(result.frames)
        if (result.requestHandshake) onOpened()
    }

    private fun bleOpened() {
        bleReady = true
        bleFinished = false
        bleRetries = 0
        val result = router.opened(HybridLeg.BLE)
        dispatch(result.frames)
        if (result.requestHandshake) onOpened()
    }

    private fun receive(
        leg: HybridLeg,
        frame: JSONObject,
    ) {
        if (router.acceptsChallenge(leg, frame)) onReceived(frame)
    }

    private fun dispatch(frames: List<HybridRoutedFrame>): Boolean {
        var sent = false
        frames.forEach { routed ->
            val accepted =
                when (routed.leg) {
                    HybridLeg.LAN -> lanReady && lan.send(routed.frame)
                    HybridLeg.BLE -> bleReady && ble.send(routed.frame)
                }
            if (accepted) router.sendAccepted(routed) else router.sendFailed(routed)
            sent = sent || accepted
        }
        return sent
    }

    override fun connect() {
        lan.connect()
        ble.connect()
    }

    override fun send(frame: JSONObject): Boolean = dispatch(router.route(frame))

    override fun disconnect() {
        stopped = true
        timers.removeCallbacksAndMessages(null)
        lanReady = false
        bleReady = false
        router.closed(HybridLeg.LAN)
        router.closed(HybridLeg.BLE)
        lan.disconnect()
        ble.disconnect()
    }
}

private const val LAN_RETRY_FLOOR_MS = 3_000L
private const val LAN_RETRY_CEILING_MS = 30_000L
