package app.cadenza.remote

import android.content.ComponentName
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.MaterialExpressiveTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.expressiveLightColorScheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.Density
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.test.core.app.ApplicationProvider
import app.cadenza.remote.data.HostProfile
import app.cadenza.remote.data.LyricDocument
import app.cadenza.remote.data.LyricLine
import app.cadenza.remote.data.SingSession
import app.cadenza.remote.model.RemoteModel
import app.cadenza.remote.model.commandResultInternal
import app.cadenza.remote.network.RemoteConnection
import app.cadenza.remote.ui.LyricsScreen
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.ExternalResource
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.util.UUID

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [31], qualifiers = "w360dp-h800dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SingControlsUiTest {
    @get:Rule(order = 0)
    val testHost =
        object : ExternalResource() {
            override fun before() {
                val context = ApplicationProvider.getApplicationContext<CadenzaApplication>()
                shadowOf(context.packageManager).addActivityIfNotPresent(ComponentName(context, ComponentActivity::class.java))
            }
        }

    @get:Rule(order = 1)
    val compose = createAndroidComposeRule<ComponentActivity>()
    private val app get() = ApplicationProvider.getApplicationContext<CadenzaApplication>()
    private val models = ViewModelStore()
    private lateinit var model: RemoteModel
    private val hostId = UUID(0, 1).toString()
    private val remoteId = UUID(0, 2).toString()

    @Before
    fun resetStorage() {
        app.database.close()
        app.deleteDatabase("cadence.sqlite")
    }

    @After
    fun closeModel() {
        compose.runOnUiThread { models.clear() }
        app.database.close()
    }

    @Test
    fun micTapStartsSingAtHalfWithoutOpeningSlider() {
        seedProfile()
        openApp()
        val sent = mutableListOf<JSONObject>()
        val occurrenceId =
            requireNotNull(
                model.state.value.snapshot
                    ?.current
                    ?.occurrenceId,
            )
        connectForSing(sent)
        compose.onNodeWithContentDescription("Start Sing at 50%").assertIsDisplayed()
        compose.onAllNodesWithText("Sing mode").assertCountEquals(0)
        captureEvidence(compose, "sing-ready-phone-light-mic-v7")
        compose.onNodeWithContentDescription("Start Sing at 50%").performTouchInput {
            down(center)
            up()
        }
        compose.waitUntil(5_000) { sent.any { it.actionKind() == "sing.enable" } }
        val enable = sent.first { it.actionKind() == "sing.enable" }
        assertEquals(occurrenceId, enable.actionOccurrence())
        compose.onNodeWithContentDescription("Starting Sing, 50%").assertIsDisplayed()
        compose.onAllNodesWithContentDescription(SLIDER_DESCRIPTION).assertCountEquals(0)
        captureEvidence(compose, "sing-starting-phone-light-mic-v7")
    }

    @Test
    fun activeSliderPersistsAndStopsAtOneHundredAfterHostConfirmation() {
        seedProfile()
        openApp()
        val sent = mutableListOf<JSONObject>()
        val occurrenceId =
            requireNotNull(
                model.state.value.snapshot
                    ?.current
                    ?.occurrenceId,
            )
        connectForSing(sent)

        compose.onNodeWithContentDescription("Start Sing at 50%").performClick()
        compose.waitUntil(5_000) { sent.any { it.actionKind() == "sing.enable" } }
        val enable = sent.first { it.actionKind() == "sing.enable" }
        assertEquals(occurrenceId, enable.actionOccurrence())
        assertEquals(1, sent.count { it.actionKind() == "sing.enable" })
        compose.onAllNodesWithContentDescription(SLIDER_DESCRIPTION).assertCountEquals(0)

        compose.runOnUiThread { publishSingSession("active", 50) }
        runBlocking { model.commandResultInternal(commandResult(enable)) }
        compose.waitForIdle()
        val activeSlider = compose.onNodeWithContentDescription(SLIDER_DESCRIPTION).assertIsDisplayed()
        assertEquals("50% vocal level", activeSlider.fetchSemanticsNode().config[SemanticsProperties.StateDescription])
        captureEvidence(compose, "sing-active-phone-light-slider-v7")
        activeSlider.performTouchInput {
            val start = center
            down(start)
            moveTo(Offset(start.x, start.y - 40f), delayMillis = 80)
            up()
        }
        compose.waitUntil(5_000) { sent.any { it.actionKind() == "sing.mix" } }
        compose.onNodeWithContentDescription(SLIDER_DESCRIPTION).assertIsDisplayed()
        compose.onAllNodesWithContentDescription("Start Sing at 50%").assertCountEquals(0)
        val mix = sent.first { it.actionKind() == "sing.mix" }
        assertEquals(occurrenceId, mix.actionOccurrence())
        runBlocking { model.commandResultInternal(commandResult(mix)) }
        compose.runOnUiThread { publishSingSession("active", mix.actionVocalPercent()) }
        compose.waitForIdle()
        compose.onNodeWithContentDescription(SLIDER_DESCRIPTION).assertIsDisplayed()
        activeSlider.performSemanticsAction(SemanticsActions.SetProgress) { setProgress -> assertTrue(setProgress(100f)) }
        compose.waitUntil(5_000) { sent.any { it.actionKind() == "sing.disable" } }
        val disable = sent.first { it.actionKind() == "sing.disable" }
        assertEquals(occurrenceId, disable.actionOccurrence())
        compose.onNodeWithContentDescription(SLIDER_DESCRIPTION).assertIsDisplayed()
        assertEquals(
            "Stopping Sing, 100%",
            compose
                .onNodeWithContentDescription(SLIDER_DESCRIPTION)
                .fetchSemanticsNode()
                .config[SemanticsProperties.StateDescription],
        )
        captureEvidence(compose, "sing-stopping-phone-light-slider-v7")

        runBlocking { model.commandResultInternal(commandResult(disable)) }
        compose.runOnUiThread { publishSingSession("ready", 50) }
        compose.waitForIdle()
        compose.onNodeWithContentDescription("Start Sing at 50%").assertIsDisplayed()
        compose.onAllNodesWithContentDescription(SLIDER_DESCRIPTION).assertCountEquals(0)
        captureEvidence(compose, "sing-stopped-phone-light-mic-v7")
    }

    @Test
    @Config(qualifiers = "w1000dp-h800dp-night-mdpi")
    fun activeSliderFitsDarkTabletAtLargeText() {
        seedProfile()
        openApp(fontScale = 2f)
        connectForRender()
        compose.runOnUiThread { publishSingSession("active", 50) }
        compose.waitForIdle()
        val slider = compose.onNodeWithContentDescription(SLIDER_DESCRIPTION)
        slider.assertIsDisplayed()
        compose.onAllNodesWithText("Sing mode").assertCountEquals(0)
        captureEvidence(compose, "sing-active-tablet-dark-large-text-slider-v7")
        val bounds = slider.fetchSemanticsNode().boundsInRoot
        val lyricBounds = compose.onNodeWithText("Je chante avec toi").fetchSemanticsNode().boundsInRoot
        val translationBounds = compose.onNodeWithText("I sing with you").fetchSemanticsNode().boundsInRoot
        val screen = compose.onRoot().fetchSemanticsNode().boundsInRoot
        assertTrue("The vocal slider must stay within the tablet window", bounds.right <= screen.right)
        assertTrue("Sing control must stay outside the lyric text rail", bounds.left >= lyricBounds.right)
        assertTrue("Sing control must stay outside the translated lyric text rail", bounds.left >= translationBounds.right)
        assertTrue("The vocal slider must retain a usable vertical target", bounds.height >= 104f)
    }

    @Test
    fun activeSliderFitsPhoneAtLargeText() {
        seedProfile()
        openApp(fontScale = 2f)
        connectForRender()
        compose.runOnUiThread { publishSingSession("active", 50) }
        compose.waitForIdle()
        val slider = compose.onNodeWithContentDescription(SLIDER_DESCRIPTION)
        slider.assertIsDisplayed()
        captureEvidence(compose, "sing-active-phone-light-large-text-slider-v7")
        val seekBounds = compose.onNodeWithContentDescription("Playback position").fetchSemanticsNode().boundsInRoot
        assertTrue("Sing slider must sit above the playback seek slider", slider.fetchSemanticsNode().boundsInRoot.bottom < seekBounds.top)
        val bounds = slider.fetchSemanticsNode().boundsInRoot
        val lyricBounds = compose.onNodeWithText("Je chante avec toi").fetchSemanticsNode().boundsInRoot
        val translationBounds = compose.onNodeWithText("I sing with you").fetchSemanticsNode().boundsInRoot
        val screen = compose.onRoot().fetchSemanticsNode().boundsInRoot
        assertTrue("The vocal slider must stay within the phone window", bounds.right <= screen.right)
        assertTrue("Sing control must stay outside the lyric text rail", bounds.left >= lyricBounds.right)
        assertTrue("Sing control must stay outside the translated lyric text rail", bounds.left >= translationBounds.right)
        assertTrue("The vocal slider must retain a usable vertical target", bounds.height >= 104f)
    }

    @Test
    fun accessibilityCanAdjustPersistentVocalSlider() {
        seedProfile()
        openApp()
        val sent = mutableListOf<JSONObject>()
        val occurrenceId =
            requireNotNull(
                model.state.value.snapshot
                    ?.current
                    ?.occurrenceId,
            )
        connectForSing(sent, status = "active", vocalPercent = 50)
        compose.waitForIdle()
        val slider = compose.onNodeWithContentDescription(SLIDER_DESCRIPTION).assertIsDisplayed().assertIsEnabled()
        assertEquals("50% vocal level", slider.fetchSemanticsNode().config[SemanticsProperties.StateDescription])
        slider.performSemanticsAction(SemanticsActions.SetProgress) { setProgress -> assertTrue(setProgress(75f)) }
        compose.waitUntil(5_000) { sent.any { it.actionKind() == "sing.mix" } }
        val mix = sent.first { it.actionKind() == "sing.mix" }
        assertEquals(75, mix.actionVocalPercent())
        assertEquals(occurrenceId, mix.actionOccurrence())
    }

    private fun connectForRender() {
        compose.runOnUiThread {
            val now = SystemClock.elapsedRealtime()
            repeat(3) { model.clock.observe(now, now, now, now) }
            model.mutable.update { it.copy(connected = true, lastStateAt = now) }
        }
        compose.waitForIdle()
    }

    private fun connectForSing(
        sent: MutableList<JSONObject>,
        status: String = "ready",
        vocalPercent: Int = 50,
    ) {
        compose.runOnUiThread {
            model.connection =
                object : RemoteConnection {
                    override fun connect() = Unit

                    override fun send(frame: JSONObject): Boolean {
                        sent += frame
                        return true
                    }

                    override fun disconnect() = Unit
                }
            model.foreground = true
            val now = SystemClock.elapsedRealtime()
            repeat(3) { model.clock.observe(now, now, now, now) }
            publishSingSession(status, vocalPercent)
            model.mutable.update { it.copy(connected = true, lastStateAt = now) }
        }
    }

    private fun openApp(fontScale: Float = 1f) {
        compose.runOnUiThread {
            model = RemoteModel(app, ioDispatcher = Dispatchers.Unconfined)
            models.put("remote", model)
        }
        compose.setContent {
            val state by model.state.collectAsStateWithLifecycle()
            val document = remember(state.snapshot?.current?.occurrenceId) { lyrics(state.snapshot?.current?.occurrenceId) }
            CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, fontScale)) {
                MaterialExpressiveTheme(
                    colorScheme = if (isSystemInDarkTheme()) darkColorScheme() else expressiveLightColorScheme(),
                ) {
                    Surface(Modifier.fillMaxSize()) {
                        LyricsScreen(model, state.copy(lyrics = document))
                    }
                }
            }
        }
        compose.waitUntil(5_000) { model.state.value.loaded }
        compose.waitForIdle()
    }

    private fun seedProfile() {
        val profile = HostProfile(hostId, "Test Cadenza Host", "10.0.0.5", 43127, remoteId)
        app.database.saveProfile(profile)
        app.database.saveState(hostId, syntheticHostSnapshot(hostId, remoteId, emptyQueue = true, playing = true, sing = true))
        app.settings.write("active_host" to hostId)
    }

    private fun lyrics(occurrenceId: String?): LyricDocument? =
        occurrenceId?.let {
            LyricDocument(
                occurrenceId = it,
                revision = "sing-ui-test",
                translationSource = "machine",
                lines =
                    listOf(
                        LyricLine("first", "La nuit s’éveille", 0, 25_000, "The night awakens"),
                        LyricLine("second", "Je chante avec toi", 30_000, 45_000, "I sing with you"),
                        LyricLine("third", "La musique nous guide", 50_000, 65_000, "The music guides us"),
                    ),
                issue = null,
            )
        }

    private fun publishSingSession(
        status: String,
        vocalPercent: Int,
    ) {
        val snapshot =
            requireNotNull(model.state.value.snapshot).copy(
                sing = SingSession(status, vocalPercent, null, "mlx-mel-roformer", "pinned", null),
            )
        model.hostSnapshot = snapshot
        model.mutable.update { it.copy(capabilities = it.capabilities + "sing.mode", snapshot = snapshot) }
    }

    private fun JSONObject.actionKind(): String? = optJSONObject("action")?.optString("kind")

    private fun JSONObject.actionOccurrence(): String = getJSONObject("action").getString("occurrence_id")

    private fun JSONObject.actionVocalPercent(): Int = getJSONObject("action").getInt("vocal_percent")

    private fun commandResult(command: JSONObject): JSONObject =
        JSONObject().put("command_id", command.getString("command_id")).put("outcome", "applied")

    private companion object {
        const val SLIDER_DESCRIPTION = "Sing vocal level. 100% turns Sing off"
    }
}
