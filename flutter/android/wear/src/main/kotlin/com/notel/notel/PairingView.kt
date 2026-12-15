package com.notel.notel

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.material.Button
import androidx.wear.compose.material.Text
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter

/**
 * PKG-4: the signed-out surface is the pairing screen, in full (Juno
 * ruling §3.1). Every string is Juno's, byte-exact (JUNO-RULING.md
 * §1, §6 strings 1–7); the QR is rendered on-watch from the pairing
 * code string, no image assets. Token invalid renders this same
 * surface byte-identically (§3.2) — there is no error state here.
 */
internal sealed interface PairingUiState {
    /** A code is live: QR, expiry, and the waiting line. */
    data class ShowingCode(val code: String, val lifetimeMinutes: Int) : PairingUiState
    /** A start call is in flight or retrying: title and instruction only. */
    data object Starting : PairingUiState
    data object Expired : PairingUiState
    data object Denied : PairingUiState
}

@Composable
internal fun PairingView(state: PairingUiState, onNewCode: () -> Unit, onDictate: () -> Unit) {
    Column(
        modifier = Modifier.fillMaxSize().background(Navy)
            .pointerInput(onDictate) { detectTapGestures(onDoubleTap = { onDictate() }) }
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp, vertical = 14.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            stringResource(R.string.pairing_title),
            color = Color.White,
            fontSize = 17.sp,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(8.dp))
        when (state) {
            is PairingUiState.ShowingCode -> {
                QrCodeImage(pairingQrContent(state.code))
                Spacer(Modifier.height(8.dp))
                PairingLine(stringResource(R.string.pairing_scan))
                Spacer(Modifier.height(6.dp))
                PairingLine(stringResource(R.string.pairing_expires, state.lifetimeMinutes))
                Spacer(Modifier.height(6.dp))
                PairingLine(stringResource(R.string.pairing_waiting))
            }
            PairingUiState.Starting -> {
                Spacer(Modifier.height(6.dp))
                PairingLine(stringResource(R.string.pairing_scan))
            }
            PairingUiState.Expired -> {
                Spacer(Modifier.height(6.dp))
                PairingLine(stringResource(R.string.pairing_expired))
                Spacer(Modifier.height(10.dp))
                Button(onClick = onNewCode) {
                    Text(stringResource(R.string.pairing_new_code))
                }
            }
            PairingUiState.Denied -> {
                Spacer(Modifier.height(6.dp))
                PairingLine(stringResource(R.string.pairing_denied))
                Spacer(Modifier.height(10.dp))
                Button(onClick = onNewCode) {
                    Text(stringResource(R.string.pairing_new_code))
                }
            }
        }
    }
}

@Composable
private fun PairingLine(text: String) {
    Text(
        text,
        color = Color.White.copy(alpha = 0.85f),
        fontSize = 12.sp,
        lineHeight = 15.sp,
        textAlign = TextAlign.Center,
    )
}

/** The QR rendered from the code string at draw time (ZXing); the
 *  matrix carries its own quiet zone. White field, black modules —
 *  the scan contrast a phone camera needs. */
@Composable
private fun QrCodeImage(content: String) {
    val sizePx = 360
    val bitmap = remember(content) {
        val matrix = QRCodeWriter().encode(content, BarcodeFormat.QR_CODE, sizePx, sizePx)
        val bmp = Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888)
        for (x in 0 until sizePx) {
            for (y in 0 until sizePx) {
                bmp.setPixel(
                    x, y,
                    if (matrix[x, y]) android.graphics.Color.BLACK else android.graphics.Color.WHITE,
                )
            }
        }
        bmp
    }
    Image(
        bitmap = bitmap.asImageBitmap(),
        contentDescription = null,
        modifier = Modifier.size(118.dp).background(Color.White).padding(4.dp),
    )
}

/** Juno §3.5, second surface: signed in, first fetch failed, nothing
 *  persisted yet. Strings 36–38, byte-exact. */
@Composable
internal fun LoadFailedView(onRetry: () -> Unit) {
    Column(
        modifier = Modifier.fillMaxSize().background(Navy)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp, vertical = 14.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            stringResource(R.string.load_failed_title),
            color = Color.White,
            fontSize = 15.sp,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(8.dp))
        PairingLine(stringResource(R.string.load_failed_body))
        Spacer(Modifier.height(10.dp))
        Button(onClick = onRetry) {
            Text(stringResource(R.string.try_again))
        }
    }
}
