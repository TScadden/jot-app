package com.notel.notel

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.material.Text

internal enum class WatchLogStage { IDLE, LISTENING, SAVING, SAVED, NO_TEXT, NOT_SAVED, UNAVAILABLE }

@Composable
internal fun WatchLogView(stage: WatchLogStage, pending: Boolean, onRetry: () -> Unit, onDone: () -> Unit) {
    Column(
        Modifier.fillMaxSize().background(TabsNight).verticalScroll(rememberScrollState())
            .padding(horizontal = 26.dp, vertical = 20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(stringResource(R.string.watch_quick_log), fontSize = 13.sp, color = TabsLilac)
        if (stage == WatchLogStage.SAVED) {
            Image(painterResource(R.drawable.watch_bandit), contentDescription = null,
                modifier = Modifier.padding(top = 4.dp).size(44.dp))
        }
        val title = when (stage) {
            WatchLogStage.IDLE, WatchLogStage.LISTENING -> R.string.watch_listening
            WatchLogStage.SAVING -> R.string.watch_saving
            WatchLogStage.SAVED -> R.string.watch_saved
            WatchLogStage.NO_TEXT -> R.string.watch_no_text
            WatchLogStage.NOT_SAVED -> R.string.watch_not_saved
            WatchLogStage.UNAVAILABLE -> R.string.watch_speech_unavailable
        }
        Text(stringResource(title), modifier = Modifier.padding(top = 4.dp), fontSize = 16.sp,
            textAlign = TextAlign.Center, color = TabsLilac, fontWeight = FontWeight.Bold)
        if (stage == WatchLogStage.SAVED) {
            // A phone ACK confirms its inbox commit, not necessarily cloud sync.
            Text(stringResource(if (pending) R.string.watch_waiting_to_sync else R.string.watch_delivered),
                textAlign = TextAlign.Center, fontSize = 12.sp, color = TabsLilac)
        }
        if (stage == WatchLogStage.NO_TEXT || stage == WatchLogStage.UNAVAILABLE) {
            WatchAction(stringResource(R.string.try_again), onRetry, Modifier.padding(top = 5.dp))
        }
        if (stage != WatchLogStage.LISTENING && stage != WatchLogStage.SAVING) {
            WatchAction(stringResource(R.string.watch_done), onDone, Modifier.padding(top = 4.dp),
                secondary = stage != WatchLogStage.SAVED)
        }
    }
}
