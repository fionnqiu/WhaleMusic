package com.whalemusic.android.overlay

import android.annotation.SuppressLint
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.IBinder
import android.provider.Settings
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Shared reactive holder pushed by `WhaleViewModel` so [FloatingLyricsService]
 * displays the active lyric line and optional translation in real time.
 */
object FloatingLyricsState {
    data class DisplayLine(
        val trackTitle: String = "",
        val primaryText: String = "WhaleMusic",
        val translationText: String? = null
    )

    private val _currentLine = MutableStateFlow(DisplayLine())
    val currentLine: StateFlow<DisplayLine> = _currentLine.asStateFlow()

    private val _isRunning = MutableStateFlow(false)
    val isRunning: StateFlow<Boolean> = _isRunning.asStateFlow()

    fun updateLine(trackTitle: String, primaryText: String, translationText: String?) {
        _currentLine.value = DisplayLine(trackTitle, primaryText, translationText)
    }

    internal fun setRunning(running: Boolean) {
        _isRunning.value = running
    }
}

/**
 * Optional draggable floating lyrics overlay window rendered via [WindowManager]
 * when the user grants `SYSTEM_ALERT_WINDOW` (`Settings.canDrawOverlays`).
 */
class FloatingLyricsService : Service() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var windowManager: WindowManager? = null
    private var overlayView: View? = null
    private var primaryTextView: TextView? = null
    private var translationTextView: TextView? = null
    private var collectJob: Job? = null

    @SuppressLint("ClickableViewAccessibility")
    override fun onCreate() {
        super.onCreate()
        if (!Settings.canDrawOverlays(this)) {
            stopSelf()
            return
        }

        val wm = getSystemService(WindowManager::class.java)
        windowManager = wm

        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            val padH = dpToPx(16)
            val padV = dpToPx(10)
            setPadding(padH, padV, padH, padV)
            background = GradientDrawable().apply {
                setColor(0xCC101926.toInt())
                cornerRadius = dpToPx(16).toFloat()
                setStroke(dpToPx(1), 0x4480D8FF)
            }
        }

        val mainLine = TextView(this).apply {
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            gravity = Gravity.CENTER_HORIZONTAL
            text = FloatingLyricsState.currentLine.value.primaryText
        }

        val subLine = TextView(this).apply {
            setTextColor(0xCCBAE6FD.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            gravity = Gravity.CENTER_HORIZONTAL
            visibility = View.GONE
        }

        container.addView(mainLine)
        container.addView(subLine)
        primaryTextView = mainLine
        translationTextView = subLine
        overlayView = container

        val layoutParams = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            y = dpToPx(84)
        }

        // Allow dragging the overlay anywhere on screen
        var initialX = 0
        var initialY = 0
        var initialTouchX = 0f
        var initialTouchY = 0f
        container.setOnTouchListener { _, event ->
            when (event.action) {
                MotionEvent.ACTION_DOWN -> {
                    initialX = layoutParams.x
                    initialY = layoutParams.y
                    initialTouchX = event.rawX
                    initialTouchY = event.rawY
                    true
                }

                MotionEvent.ACTION_MOVE -> {
                    layoutParams.x = initialX + (event.rawX - initialTouchX).toInt()
                    layoutParams.y = initialY + (event.rawY - initialTouchY).toInt()
                    wm?.updateViewLayout(container, layoutParams)
                    true
                }

                else -> false
            }
        }

        wm?.addView(container, layoutParams)
        FloatingLyricsState.setRunning(true)

        collectJob = scope.launch {
            FloatingLyricsState.currentLine.collect { line ->
                primaryTextView?.text = line.primaryText.ifBlank { line.trackTitle.ifBlank { "WhaleMusic" } }
                val tr = line.translationText
                if (tr.isNullOrBlank()) {
                    translationTextView?.visibility = View.GONE
                } else {
                    translationTextView?.text = tr
                    translationTextView?.visibility = View.VISIBLE
                }
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        collectJob?.cancel()
        scope.cancel()
        overlayView?.let { view ->
            try {
                windowManager?.removeView(view)
            } catch (_: Throwable) {
                // Overlay may already be detached
            }
        }
        overlayView = null
        FloatingLyricsState.setRunning(false)
        super.onDestroy()
    }

    private fun dpToPx(dp: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            dp.toFloat(),
            resources.displayMetrics
        ).toInt()

    companion object {
        fun start(context: Context): Boolean {
            if (!Settings.canDrawOverlays(context)) return false
            context.startService(Intent(context, FloatingLyricsService::class.java))
            return true
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, FloatingLyricsService::class.java))
        }
    }
}
