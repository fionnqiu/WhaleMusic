package com.whalemusic.android

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import com.whalemusic.android.ui.WhaleApp
import com.whalemusic.android.ui.WhaleViewModel
import com.whalemusic.android.ui.theme.WhaleTheme

/**
 * Single-activity Compose host wiring [WhaleApplication]'s repository and Media3 controller
 * into [WhaleViewModel] and [WhaleTheme].
 */
class MainActivity : ComponentActivity() {

    private val viewModel: WhaleViewModel by viewModels {
        val app = application as WhaleApplication
        WhaleViewModel.factory(app.repository, app.playerController)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        (application as WhaleApplication).playerController.connect()
        setContent {
            WhaleTheme {
                WhaleApp(viewModel = viewModel)
            }
        }
    }
}
