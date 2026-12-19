package com.notel.notel

import android.content.Intent
import android.os.Bundle
import androidx.wear.protolayout.ActionBuilders.AndroidActivity
import androidx.wear.protolayout.ActionBuilders.LaunchAction
import androidx.wear.protolayout.ColorBuilders.argb
import androidx.wear.protolayout.DimensionBuilders.dp
import androidx.wear.protolayout.DimensionBuilders.expand
import androidx.wear.protolayout.DimensionBuilders.sp
import androidx.wear.protolayout.LayoutElementBuilders.*
import androidx.wear.protolayout.ModifiersBuilders.Background
import androidx.wear.protolayout.ModifiersBuilders.Clickable
import androidx.wear.protolayout.ModifiersBuilders.Corner
import androidx.wear.protolayout.ModifiersBuilders.Modifiers
import androidx.wear.protolayout.ModifiersBuilders.Semantics
import androidx.wear.protolayout.ResourceBuilders.Resources
import androidx.wear.protolayout.TimelineBuilders.TimeInterval
import androidx.wear.protolayout.TimelineBuilders.Timeline
import androidx.wear.protolayout.TimelineBuilders.TimelineEntry
import androidx.wear.tiles.EventBuilders.TileEnterEvent
import androidx.wear.tiles.EventBuilders.TileInteractionEvent
import androidx.wear.tiles.RequestBuilders.ResourcesRequest
import androidx.wear.tiles.RequestBuilders.TileRequest
import androidx.wear.tiles.TileBuilders.Tile
import androidx.wear.tiles.TileService
import androidx.concurrent.futures.CallbackToFutureAdapter
import com.google.common.util.concurrent.ListenableFuture
import java.time.ZonedDateTime

private fun <T> completedTileFuture(value: T): ListenableFuture<T> =
    CallbackToFutureAdapter.getFuture { completer ->
        completer.set(value)
        "Tabs Today tile"
    }

/** Lightweight glance surface, with no network or sensor activity. */
class TabsTodayTileService : TileService() {
    override fun onTileRequest(requestParams: TileRequest) = completedTileFuture(
        Tile.Builder()
            .setResourcesVersion(RESOURCES_VERSION)
            .setTileTimeline(todayTimeline(ZonedDateTime.now()))
            .build(),
    )

    override fun onTileResourcesRequest(requestParams: ResourcesRequest) =
        completedTileFuture(Resources.Builder().setVersion(RESOURCES_VERSION).build())

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION") // Entry callback on older Wear OS releases.
    override fun onTileEnterEvent(requestParams: TileEnterEvent) = requestRefresh()

    override fun onRecentInteractionEventsAsync(events: List<TileInteractionEvent>): ListenableFuture<Void> {
        if (events.any { it.eventType == TileInteractionEvent.ENTER }) requestRefresh()
        return super.onRecentInteractionEventsAsync(events)
    }

    private fun requestRefresh() {
        WatchScoreAutoRefresh.request(this, paired = EncryptedWatchTokenStore(this).read() != null)
    }

    private fun todayTimeline(now: ZonedDateTime): Timeline {
        val paired = EncryptedWatchTokenStore(this).read() != null
        val state = if (paired) PrefsWatchSummaryStore(this).state() else null
        WatchScoreAutoRefresh.request(this, paired, state)
        val summary = state?.summary
        val layout = Timeline.Builder()
            .addTimelineEntry(TimelineEntry.fromLayoutElement(content(EMPTY_METRIC)))
        val score = complicationServerScoreText(summary, now.toLocalDate())
        if (score != EMPTY_METRIC) {
            val date = now.toLocalDate()
            layout.addTimelineEntry(
                TimelineEntry.Builder()
                    .setValidity(TimeInterval.Builder()
                        .setStartMillis(date.atStartOfDay(now.zone).toInstant().toEpochMilli())
                        .setEndMillis(date.plusDays(1).atStartOfDay(now.zone).toInstant().toEpochMilli())
                        .build())
                    .setLayout(Layout.fromLayoutElement(content(score)))
                    .build(),
            )
        }
        return layout.build()
    }

    private fun content(score: String): LayoutElement {
        val quickLogLabel = getString(R.string.watch_quick_log)
        val click = Clickable.Builder().setId("tabs-tile-quick-log")
            .setOnClick(LaunchAction.Builder().setAndroidActivity(
                AndroidActivity.Builder().setPackageName(packageName)
                    .setClassName(WatchQuickLogActivity::class.java.name).build(),
            ).build())
            .build()
        return Box.Builder().setWidth(expand()).setHeight(expand())
            .setHorizontalAlignment(HORIZONTAL_ALIGN_CENTER)
            .setVerticalAlignment(VERTICAL_ALIGN_CENTER)
            .addContent(Column.Builder().setHorizontalAlignment(HORIZONTAL_ALIGN_CENTER)
                .addContent(line(getString(R.string.watch_today), 13f, LILAC))
                .addContent(line(score, 36f, WHITE))
                .addContent(line(getString(
                    if (score == EMPTY_METRIC) R.string.wrong_day else R.string.watch_daily_score,
                ), 12f, LILAC))
                .addContent(Spacer.Builder().setHeight(dp(7f)).build())
                .addContent(Box.Builder().setWidth(dp(128f)).setHeight(dp(48f))
                    .setHorizontalAlignment(HORIZONTAL_ALIGN_CENTER).setVerticalAlignment(VERTICAL_ALIGN_CENTER)
                    .setModifiers(Modifiers.Builder().setClickable(click)
                        .setSemantics(Semantics.Builder().setContentDescription(quickLogLabel).build())
                        .setBackground(Background.Builder().setColor(argb(0xFFB6A2FF.toInt()))
                            .setCorner(Corner.Builder().setRadius(dp(24f)).build()).build()).build())
                    .addContent(line(quickLogLabel, 14f, 0xFF18102B.toInt())).build())
                .build())
            .build()
    }

    private fun line(value: String, size: Float, color: Int): Text = Text.Builder()
        .setText(value).setFontStyle(FontStyle.Builder().setSize(sp(size)).setColor(argb(color)).build())
        .setMaxLines(1).build()

    private companion object {
        const val RESOURCES_VERSION = "tabs-today-v1"
        val WHITE = 0xFFFFFFFF.toInt()
        val LILAC = 0xFFDCD0FF.toInt()
    }
}

/** Explicit Tile entry point; system dictation still requires user interaction. */
class WatchQuickLogActivity : WatchActivity() {
    override val allowTileLog = true
    override fun onCreate(savedInstanceState: Bundle?) {
        if (savedInstanceState == null) intent?.action = QUICK_LOG_ACTION
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        intent.action = QUICK_LOG_ACTION
        super.onNewIntent(intent)
    }
}
