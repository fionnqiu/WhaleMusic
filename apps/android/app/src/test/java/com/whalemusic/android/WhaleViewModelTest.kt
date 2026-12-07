package com.whalemusic.android

import com.whalemusic.android.core.UniFfiWhaleEngineRepository
import com.whalemusic.android.ui.LoopMode
import com.whalemusic.android.ui.WhaleTab
import com.whalemusic.android.ui.WhaleViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import uniffi.whale_ffi_uniffi.FfiAudioQuality
import uniffi.whale_ffi_uniffi.FfiDownloadState
import uniffi.whale_ffi_uniffi.FfiLyricLine
import uniffi.whale_ffi_uniffi.FfiPlayableSource
import uniffi.whale_ffi_uniffi.FfiSearchType
import uniffi.whale_ffi_uniffi.FfiTrack
import uniffi.whale_ffi_uniffi.FfiWhaleException
import kotlin.random.Random

@OptIn(ExperimentalCoroutinesApi::class)
class WhaleViewModelTest {

    private val testDispatcher = StandardTestDispatcher()

    @Before
    fun setUp() {
        Dispatchers.setMain(testDispatcher)
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    private fun sampleTracks(): List<FfiTrack> = listOf(
        FfiTrack("p1:1", "p1", "1", "Ocean Echo", "Whale", "Deep", 180.0, null, "{}"),
        FfiTrack("p1:2", "p1", "2", "Blue Tide", "Whale", "Deep", 210.0, null, "{}"),
        FfiTrack("p1:3", "p1", "3", "Night Harbor", "Coral", "Calm", 240.0, null, "{}")
    )

    @Test
    fun queueAndLoopModesWorkCorrectly() = runTest(testDispatcher) {
        val repo = FakeWhaleEngineRepository()
        val bridge = FakePlaybackBridge()
        val vm = WhaleViewModel(repo, bridge, testDispatcher, Random(42))
        advanceUntilIdle()

        val tracks = sampleTracks()
        vm.playTrack(tracks[0], tracks)
        advanceUntilIdle()

        assertEquals(0, vm.uiState.value.currentIndex)
        assertEquals("Ocean Echo", vm.uiState.value.currentTrack?.title)
        assertEquals(1, bridge.playedSources.size)

        // List loop next -> index 1
        vm.playNext(userInitiated = true)
        advanceUntilIdle()
        assertEquals(1, vm.uiState.value.currentIndex)

        // List loop previous -> index 0
        vm.playPrevious()
        advanceUntilIdle()
        assertEquals(0, vm.uiState.value.currentIndex)

        // Cycle to SINGLE_LOOP -> auto-advance keeps index 0
        vm.cycleLoopMode()
        assertEquals(LoopMode.SINGLE_LOOP, vm.uiState.value.loopMode)
        vm.playNext(userInitiated = false)
        advanceUntilIdle()
        assertEquals(0, vm.uiState.value.currentIndex)

        // Cycle to SHUFFLE, then back to LIST_LOOP
        vm.cycleLoopMode()
        assertEquals(LoopMode.SHUFFLE, vm.uiState.value.loopMode)
        vm.cycleLoopMode()
        assertEquals(LoopMode.LIST_LOOP, vm.uiState.value.loopMode)

        // Remove & clear queue
        vm.removeFromQueue(1)
        assertEquals(2, vm.uiState.value.queue.size)
        vm.clearQueue()
        assertTrue(vm.uiState.value.queue.isEmpty())
        assertEquals(-1, vm.uiState.value.currentIndex)
    }

    @Test
    fun fallbackBadgeAndFallbackExhaustedManualSearch() = runTest(testDispatcher) {
        val repo = FakeWhaleEngineRepository()
        val bridge = FakePlaybackBridge()
        val tracks = sampleTracks()

        // First track succeeds via fallback source
        repo.nextResolveSource = { _, quality ->
            FfiPlayableSource(
                uri = "https://alt.example.com/1.flac",
                isLocal = false,
                headers = emptyMap(),
                quality = quality,
                mimeHint = "audio/flac",
                resolvedPluginId = "alt_source",
                fallbackUsed = true,
                expiresAtMs = null
            )
        }

        val vm = WhaleViewModel(repo, bridge, testDispatcher)
        advanceUntilIdle()

        vm.playTrack(tracks[0], tracks)
        advanceUntilIdle()

        assertTrue(vm.uiState.value.fallbackNotice?.contains("alt_source") == true)
        assertNull(vm.uiState.value.fallbackExhaustedTrack)

        // Second track triggers FallbackExhausted
        repo.nextResolveSource = { _, _ ->
            throw FfiWhaleException.FallbackExhausted("All fallback sources failed")
        }
        vm.playNext(userInitiated = true)
        advanceUntilIdle()

        assertEquals(tracks[1], vm.uiState.value.fallbackExhaustedTrack)
        assertTrue(vm.uiState.value.playbackError?.contains("All fallback sources failed") == true)

        // Trigger manual fallback search jumps to SEARCH with prefilled query
        repo.installPluginFromUrl("https://example.com/p1.js")
        vm.refreshAllData()
        advanceUntilIdle()

        vm.triggerManualFallbackSearch(tracks[1])
        advanceUntilIdle()

        assertEquals(WhaleTab.SEARCH, vm.uiState.value.selectedTab)
        assertEquals("Blue Tide Whale", vm.uiState.value.searchQuery)
        assertNotNull(vm.uiState.value.searchResult)
        assertEquals(1, vm.uiState.value.searchResult?.tracks?.size)
    }

    @Test
    fun lyricActiveLineIndexAndTranslationToggle() = runTest(testDispatcher) {
        val lines = listOf(
            FfiLyricLine(1000uL, "First", "一"),
            FfiLyricLine(5000uL, "Second", "二"),
            FfiLyricLine(12000uL, "Third", "三")
        )
        assertEquals(-1, WhaleViewModel.findActiveLyricLineIndex(lines, 500L))
        assertEquals(0, WhaleViewModel.findActiveLyricLineIndex(lines, 1000L))
        assertEquals(0, WhaleViewModel.findActiveLyricLineIndex(lines, 4999L))
        assertEquals(1, WhaleViewModel.findActiveLyricLineIndex(lines, 5000L))
        assertEquals(2, WhaleViewModel.findActiveLyricLineIndex(lines, 99000L))

        val repo = FakeWhaleEngineRepository()
        val bridge = FakePlaybackBridge()
        val vm = WhaleViewModel(repo, bridge, testDispatcher)
        advanceUntilIdle()

        vm.playTrack(sampleTracks().first())
        advanceUntilIdle()

        vm.seekTo(6000L)
        advanceUntilIdle()
        assertEquals(1, vm.uiState.value.activeLyricIndex)

        assertTrue(vm.uiState.value.showTranslation)
        vm.toggleTranslation()
        assertFalse(vm.uiState.value.showTranslation)
    }

    @Test
    fun pluginSearchPlaylistFavoritesAndDownloadsFlow() = runTest(testDispatcher) {
        val repo = FakeWhaleEngineRepository()
        val vm = WhaleViewModel(repo, FakePlaybackBridge(), testDispatcher)
        advanceUntilIdle()

        // Install plugin, toggle enabled, save user variables, run debug console
        vm.installPluginFromUrl("https://example.com/source.js")
        advanceUntilIdle()
        assertEquals(1, vm.uiState.value.plugins.size)
        val pluginId = vm.uiState.value.plugins.first().id

        vm.setPluginUserVars(pluginId, mapOf("token" to "secret-123"))
        advanceUntilIdle()
        assertEquals("secret-123", vm.uiState.value.plugins.first().userVarsValues["token"])

        vm.runDebugPlugin(pluginId, "search", "[\"whale\", 1, \"music\"]")
        advanceUntilIdle()
        assertTrue(vm.uiState.value.debugResult?.ok == true)
        assertTrue(vm.uiState.value.logs.isNotEmpty())

        // Search
        vm.setSearchQuery("Echo")
        vm.setSearchType(FfiSearchType.MUSIC)
        vm.performSearch()
        advanceUntilIdle()
        val foundTrack = vm.uiState.value.searchResult?.tracks?.firstOrNull()
        assertNotNull(foundTrack)

        // Favorites & Playlists
        vm.toggleFavorite(foundTrack!!)
        advanceUntilIdle()
        assertTrue(foundTrack.uid in vm.uiState.value.favoriteUids)

        vm.createPlaylist("Roadtrip")
        advanceUntilIdle()
        val playlist = vm.uiState.value.playlists.first()
        vm.selectPlaylist(playlist)
        vm.addTrackToPlaylist(playlist.id, foundTrack)
        advanceUntilIdle()
        assertEquals(1, vm.uiState.value.selectedPlaylistTracks.size)

        // Downloads enqueue / pause / resume / cancel
        vm.enqueueDownload(listOf(foundTrack), FfiAudioQuality.HIGH)
        advanceUntilIdle()
        val dlId = vm.uiState.value.downloads.first().id
        assertEquals(FfiDownloadState.DOWNLOADING, vm.uiState.value.downloads.first().state)

        vm.pauseDownload(dlId)
        advanceUntilIdle()
        assertEquals(FfiDownloadState.PAUSED, vm.uiState.value.downloads.first().state)

        vm.resumeDownload(dlId)
        advanceUntilIdle()
        assertEquals(FfiDownloadState.DOWNLOADING, vm.uiState.value.downloads.first().state)

        vm.cancelDownload(dlId)
        advanceUntilIdle()
        assertEquals(FfiDownloadState.CANCELLED, vm.uiState.value.downloads.first().state)
    }

    @Test
    fun uniFfiRepositoryDegradesGracefullyWithoutNativeSo() {
        val repo = UniFfiWhaleEngineRepository("/tmp/whale_test_nonexistent")
        val initialized = repo.ensureInitialized()
        assertFalse(initialized)
        assertNotNull(repo.initError.value)
        repo.close()
    }
}
