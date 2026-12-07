import { avSession } from '@kit.AVSessionKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Track } from '../bridge/WhaleCoreBridge';

const DOMAIN = 0x0026;

export interface AVSessionCallbacks {
  onPlay: () => void;
  onPause: () => void;
  onStop: () => void;
  onNext: () => void;
  onPrevious: () => void;
  onSeek: (timeMs: number) => void;
  onToggleFavorite: (assetId: string) => void;
}

/**
 * Coordinates HarmonyOS Media Controller (`avSession`) metadata, playback state,
 * lock-screen/control-center transport buttons, and progress scrubbing.
 */
export class AVSessionManager {
  private session: avSession.AVSession | null = null;
  private initialized: boolean = false;

  async init(context: common.UIAbilityContext | undefined, callbacks: AVSessionCallbacks): Promise<void> {
    if (this.initialized || context === undefined) {
      return;
    }
    try {
      const created = await avSession.createAVSession(context, 'WhaleMusic', 'audio');
      this.session = created;
      created.on('play', () => {
        callbacks.onPlay();
      });
      created.on('pause', () => {
        callbacks.onPause();
      });
      created.on('stop', () => {
        callbacks.onStop();
      });
      created.on('playNext', () => {
        callbacks.onNext();
      });
      created.on('playPrevious', () => {
        callbacks.onPrevious();
      });
      created.on('seek', (time: number) => {
        callbacks.onSeek(time);
      });
      created.on('toggleFavorite', (assetId: string) => {
        callbacks.onToggleFavorite(assetId);
      });
      await created.activate();
      this.initialized = true;
      hilog.info(DOMAIN, 'WhaleAVSession', 'AVSession activated');
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleAVSession', 'AVSession init failed: %{public}s', JSON.stringify(err));
    }
  }

  async setMetadata(track: Track, durationMs: number, rawLyric?: string): Promise<void> {
    if (this.session === null) {
      return;
    }
    try {
      const meta: avSession.AVMetadata = {
        assetId: track.uid,
        title: track.title,
        artist: track.artist,
        album: track.album ?? 'WhaleMusic',
        duration: durationMs > 0 ? durationMs : Math.round((track.duration_sec ?? 0) * 1000),
        mediaImage: track.artwork_url,
        lyric: rawLyric
      };
      await this.session.setAVMetadata(meta);
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleAVSession', 'setAVMetadata warning: %{public}s', JSON.stringify(err));
    }
  }

  async setPlaybackState(
    isPlaying: boolean,
    positionMs: number,
    durationMs: number,
    isFavorite: boolean,
    loopMode: avSession.LoopMode = avSession.LoopMode.LOOP_MODE_LIST
  ): Promise<void> {
    if (this.session === null) {
      return;
    }
    try {
      const state: avSession.AVPlaybackState = {
        state: isPlaying ? avSession.PlaybackState.PLAYBACK_STATE_PLAY : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
        speed: 1.0,
        position: {
          elapsedTime: Math.max(0, Math.floor(positionMs)),
          updateTime: Date.now()
        },
        duration: Math.max(0, Math.floor(durationMs)),
        loopMode: loopMode,
        isFavorite: isFavorite
      };
      await this.session.setAVPlaybackState(state);
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleAVSession', 'setAVPlaybackState warning: %{public}s', JSON.stringify(err));
    }
  }

  async release(): Promise<void> {
    if (this.session === null) {
      return;
    }
    try {
      this.session.off('play');
      this.session.off('pause');
      this.session.off('stop');
      this.session.off('playNext');
      this.session.off('playPrevious');
      this.session.off('seek');
      this.session.off('toggleFavorite');
      await this.session.deactivate();
      await this.session.destroy();
    } catch (_err) {
      // Ignore cleanup errors during Ability teardown.
    }
    this.session = null;
    this.initialized = false;
  }
}
