package com.whalemusic.android.ui.theme

import android.content.Context
import android.graphics.Bitmap
import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.core.graphics.drawable.toBitmap
import androidx.palette.graphics.Palette
import coil.ImageLoader
import coil.request.ImageRequest
import coil.request.SuccessResult
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private val WhaleLightColors = lightColorScheme(
    primary = Color(0xFF006493),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFCAE6FF),
    onPrimaryContainer = Color(0xFF001E30),
    secondary = Color(0xFF50606F),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0xFFD3E5F6),
    onSecondaryContainer = Color(0xFF0C1D29),
    tertiary = Color(0xFF006874),
    background = Color(0xFFF7F9FC),
    onBackground = Color(0xFF181C20),
    surface = Color(0xFFF7F9FC),
    onSurface = Color(0xFF181C20),
    surfaceVariant = Color(0xFFDDE3EA),
    onSurfaceVariant = Color(0xFF41474D)
)

private val WhaleDarkColors = darkColorScheme(
    primary = Color(0xFF8DCEFF),
    onPrimary = Color(0xFF00344F),
    primaryContainer = Color(0xFF004B70),
    onPrimaryContainer = Color(0xFFCAE6FF),
    secondary = Color(0xFFB7C9D9),
    onSecondary = Color(0xFF22323F),
    secondaryContainer = Color(0xFF394956),
    onSecondaryContainer = Color(0xFFD3E5F6),
    tertiary = Color(0xFF4FD8EB),
    background = Color(0xFF0F1418),
    onBackground = Color(0xFFE0E3E8),
    surface = Color(0xFF12181E),
    onSurface = Color(0xFFE0E3E8),
    surfaceVariant = Color(0xFF3A434B),
    onSurfaceVariant = Color(0xFFC1C7CE)
)

/**
 * Extracts a vibrant/muted seed [Color] from the given artwork URL via Coil + AndroidX Palette.
 * Used for the ambient NowPlaying artwork halo and optional adaptive surface accents.
 */
suspend fun extractArtworkSeedColor(context: Context, artworkUrl: String?): Color? {
    if (artworkUrl.isNullOrBlank()) return null
    return withContext(Dispatchers.IO) {
        try {
            val loader = ImageLoader(context)
            val request = ImageRequest.Builder(context)
                .data(artworkUrl)
                .allowHardware(false) // Palette requires software-accessible pixels
                .size(128)
                .build()
            val result = loader.execute(request) as? SuccessResult ?: return@withContext null
            val bitmap: Bitmap = result.drawable.toBitmap()
            val palette = Palette.from(bitmap).generate()
            val argb = palette.getVibrantColor(
                palette.getMutedColor(
                    palette.getDominantColor(0xFF006493.toInt())
                )
            )
            Color(argb)
        } catch (_: Throwable) {
            null
        }
    }
}

/**
 * Remembers the extracted artwork color for the current [artworkUrl], falling back to the theme's
 * primary color while loading or when unavailable.
 */
@Composable
fun rememberArtworkAccentColor(artworkUrl: String?, fallback: Color): Color {
    val context = LocalContext.current
    var accent by remember(artworkUrl) { mutableStateOf(fallback) }
    LaunchedEffect(artworkUrl, fallback) {
        accent = extractArtworkSeedColor(context, artworkUrl) ?: fallback
    }
    return accent
}

/**
 * Material Design 3 theme supporting Android 12+ Dynamic Color and optional artwork-tinted primary.
 */
@Composable
fun WhaleTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    dynamicColor: Boolean = true,
    content: @Composable () -> Unit
) {
    val context = LocalContext.current
    val baseScheme: ColorScheme = when {
        dynamicColor && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> {
            if (darkTheme) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        }
        darkTheme -> WhaleDarkColors
        else -> WhaleLightColors
    }

    MaterialTheme(
        colorScheme = baseScheme,
        typography = Typography(),
        content = content
    )
}
