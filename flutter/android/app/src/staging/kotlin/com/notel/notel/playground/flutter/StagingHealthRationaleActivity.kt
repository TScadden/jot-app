package com.notel.notel.playground.flutter

import android.app.Activity
import android.content.pm.PackageManager
import android.os.Bundle
import android.graphics.Color
import android.text.Html
import android.widget.ScrollView
import android.widget.TextView

/**
 * Static red-package privacy rationale. Never initializes Flutter, opens a
 * session, requests a permission, or reads Health Connect. The public Play
 * privacy page must be served byte-for-byte from the bundled HTML asset.
 */
class StagingHealthRationaleActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        @Suppress("DEPRECATION")
        val metadata = packageManager.getApplicationInfo(packageName, PackageManager.GET_META_DATA).metaData
        if (packageName != "com.notel.notel.staging" ||
            metadata?.getBoolean("tabs_staging_health_prompt_candidate", false) != true ||
            intent.action !in setOf(
                "androidx.health.ACTION_SHOW_PERMISSIONS_RATIONALE",
                "android.intent.action.VIEW_PERMISSION_USAGE",
            )) {
            finish()
            return
        }

        val html = try {
            assets.open("tabs-staging-privacy.html").bufferedReader(Charsets.UTF_8).use { it.readText() }
        } catch (_: Exception) {
            // Missing policy must never fall back to production or request data.
            finish()
            return
        }
        val policy = html.substringAfter("<main>", "").substringBefore("</main>", "")
        if (policy.isBlank()) {
            finish()
            return
        }
        // Parse only our bundled, static body. No WebView, remote resources,
        // clickable external links, scripts, storage or network operations.
        val text = TextView(this).apply {
            setTextColor(Color.rgb(32, 32, 42))
            textSize = 16f
            setPadding(24, 24, 24, 24)
            this.text = Html.fromHtml(policy, Html.FROM_HTML_MODE_LEGACY)
        }
        setContentView(ScrollView(this).apply {
            setBackgroundColor(Color.WHITE)
            addView(text)
        })
    }
}
