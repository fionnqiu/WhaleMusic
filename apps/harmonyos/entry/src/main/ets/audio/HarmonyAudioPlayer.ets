import { media } from '@kit.MediaKit';
import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PlayableSource } from '../bridge/WhaleCoreBridge';

const DOMAIN = 0x0026;

export interface PlayerEventHandlers {
  onStateChange: (state: media.AVPlayerState, isPlaying: boolean) => void;
  onTimeUpdate: (timeMs: number) => void;
  onDurationUpdate: (durationMs: number) => void;
  onCompleted: () => void;
  onError: (message: string) => void;
}

/**
 * Native HarmonyOS AVPlayer wrapper supporting:
 * - Remote HTTP streams with custom headers via `media.createMediaSourceWithUrl` + `setMediaSource`
 * - Local files via direct `avPlayer.url` (or `fd://` when opening raw sandbox paths)
 */
export class HarmonyAudioPlayer {
  private player: media.AVPlayer | null = null;
  private currentState: media.AVPlayerState = 'idle';
  private openLocalFd: number = -1;
  private handlers: PlayerEventHandlers | null = null;
  private playGeneration: number = 0;

  async ensureCreated(handlers: PlayerEventHandlers): Promise<media.AVPlayer> {
    this.handlers = handlers;
    if (this.player !== null) {
      return this.player;
    }
    const avPlayer = await media.createAVPlayer();
    this.player = avPlayer;

    avPlayer.on('stateChange', (state: media.AVPlayerState) => {
      this.currentState = state;
      hilog.info(DOMAIN, 'WhaleAudio', 'AVPlayer state -> %{public}s', state);
      if (state === 'initialized') {
        avPlayer.prepare().catch((err: BusinessError) => {
          this.handlers?.onError(`Prepare failed: ${err.message}`);
        });
      } else if (state === 'prepared') {
        if (avPlayer.duration > 0) {
          this.handlers?.onDurationUpdate(avPlayer.duration);
        }
        avPlayer.play().catch((err: BusinessError) => {
          this.handlers?.onError(`Play failed: ${err.message}`);
        });
      } else if (state === 'completed') {
        this.handlers?.onCompleted();
      }
      const isPlaying = state === 'playing';
      this.handlers?.onStateChange(state, isPlaying);
    });

    avPlayer.on('timeUpdate', (timeMs: number) => {
      this.handlers?.onTimeUpdate(timeMs);
    });

    avPlayer.on('durationUpdate', (durationMs: number) => {
      this.handlers?.onDurationUpdate(durationMs);
    });

    avPlayer.on('error', (err: BusinessError) => {
      hilog.error(DOMAIN, 'WhaleAudio', 'AVPlayer error code=%{public}d msg=%{public}s', err.code, err.message);
      this.handlers?.onError(`Playback error (${err.code}): ${err.message}`);
    });

    return avPlayer;
  }

  private closeOpenFd(): void {
    if (this.openLocalFd >= 0) {
      try {
        fileIo.closeSync(this.openLocalFd);
      } catch (_err) {
        // Ignore already-closed fd.
      }
      this.openLocalFd = -1;
    }
  }

  async playSource(source: PlayableSource, handlers: PlayerEventHandlers): Promise<void> {
    const gen = ++this.playGeneration;
    const avPlayer = await this.ensureCreated(handlers);
    if (gen !== this.playGeneration) {
      return;
    }

    if (this.currentState !== 'idle') {
      await avPlayer.reset();
    }
    this.closeOpenFd();

    if (gen !== this.playGeneration) {
      return;
    }

    const headerKeys = Object.keys(source.headers);
    if (!source.is_local && headerKeys.length > 0) {
      // Remote plugin stream with custom Referer / Cookie / User-Agent headers
      const mediaSource = media.createMediaSourceWithUrl(source.uri, source.headers);
      await avPlayer.setMediaSource(mediaSource);
      return;
    }

    if (source.is_local && source.uri.startsWith('/')) {
      try {
        const file = fileIo.openSync(source.uri, fileIo.OpenMode.READ_ONLY);
        this.openLocalFd = file.fd;
        avPlayer.url = `fd://${file.fd}`;
        return;
      } catch (_fsErr) {
        // Fallback to direct URI string if sandbox path is already a media URI.
      }
    }

    avPlayer.url = source.uri;
  }

  async play(): Promise<void> {
    if (this.player === null) {
      return;
    }
    if (this.currentState === 'prepared' || this.currentState === 'paused' || this.currentState === 'completed') {
      await this.player.play();
    }
  }

  async pause(): Promise<void> {
    if (this.player === null) {
      return;
    }
    if (this.currentState === 'playing') {
      await this.player.pause();
    }
  }

  async seek(timeMs: number): Promise<void> {
    if (this.player === null) {
      return;
    }
    if (
      this.currentState === 'prepared' ||
      this.currentState === 'playing' ||
      this.currentState === 'paused' ||
      this.currentState === 'completed'
    ) {
      const clamped = Math.max(0, Math.floor(timeMs));
      this.player.seek(clamped, media.SeekMode.SEEK_CLOSEST);
    }
  }

  async stop(): Promise<void> {
    if (this.player === null) {
      return;
    }
    try {
      if (this.currentState !== 'idle' && this.currentState !== 'released') {
        await this.player.reset();
      }
    } catch (_err) {
      // Ignore reset errors on teardown.
    }
    this.closeOpenFd();
  }

  async release(): Promise<void> {
    this.closeOpenFd();
    if (this.player === null) {
      return;
    }
    try {
      this.player.off('stateChange');
      this.player.off('timeUpdate');
      this.player.off('durationUpdate');
      this.player.off('error');
      await this.player.release();
    } catch (_err) {
      // Ignore release errors.
    }
    this.player = null;
    this.currentState = 'released';
  }
}
