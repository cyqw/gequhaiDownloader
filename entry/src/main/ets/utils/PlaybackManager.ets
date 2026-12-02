import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { promptAction } from '@kit.ArkUI';
import { common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { avSession } from '@kit.AVSessionKit';
import { LoopMode, PlaybackTrack } from '../model/PlaybackTrack';

const BUNDLE_NAME: string = 'com.cy.gequhai.downloader';
const ABILITY_NAME: string = 'EntryAbility';
const SESSION_TAG: string = 'GequhaiPlayback';

/** 播放器对外广播的状态快照，用于驱动本地页底部控制栏。 */
export interface PlaybackSnapshot {
  key: string;
  title: string;
  singer: string;
  playing: boolean;
  positionMs: number;
  durationMs: number;
  loopMode: LoopMode;
}

/**
 * 本地文件播放器（进程内单例）。
 * 同一时刻只播放一个文件，支持顺序/单曲/随机循环与后台播放。
 */
export class PlaybackManager {
  private static instance: PlaybackManager | null = null;

  private context: common.UIAbilityContext | null = null;
  private player: media.AVPlayer | null = null;
  private currentTrack: PlaybackTrack | null = null;
  private openedFile: fs.File | null = null;
  private tracks: PlaybackTrack[] = [];
  private loopMode: LoopMode = LoopMode.SEQUENCE;

  private keyListener: ((key: string) => void) | null = null;
  private stateListeners: Array<(snapshot: PlaybackSnapshot) => void> = [];

  private session: avSession.AVSession | null = null;
  private sessionActivated: boolean = false;
  private backgroundRunning: boolean = false;

  private playing: boolean = false;
  private positionMs: number = 0;
  private durationMs: number = 0;
  private lastSessionUpdateMs: number = 0;
  private sessionUpdating: boolean = false;
  /** 定期同步播放进度到 AVSession 通知栏的定时器。 */
  private sessionUpdateTimer: number | null = null;

  static getInstance(): PlaybackManager {
    if (PlaybackManager.instance === null) {
      PlaybackManager.instance = new PlaybackManager();
    }
    return PlaybackManager.instance;
  }

  /** 应用启动时注入上下文，并异步准备媒体会话。 */
  init(context: common.UIAbilityContext): void {
    this.context = context;
    this.ensureSession().catch((e: Error) => {
      console.warn('init av session failed: ' + e.message);
    });
  }

  setListener(listener: (key: string) => void): void {
    this.keyListener = listener;
  }

  setStateListener(listener: (snapshot: PlaybackSnapshot) => void): void {
    this.stateListeners = [listener];
    this.emitState();
  }

  /** 详情页等页面追加监听，离开时移除，避免覆盖其它页面的监听。 */
  addStateListener(listener: (snapshot: PlaybackSnapshot) => void): void {
    if (this.stateListeners.indexOf(listener) < 0) {
      this.stateListeners.push(listener);
    }
    this.emitState();
  }

  removeStateListener(listener: (snapshot: PlaybackSnapshot) => void): void {
    this.stateListeners = this.stateListeners.filter((item: (snapshot: PlaybackSnapshot) => void) => {
      return item !== listener;
    });
  }

  /** 更新可播放列表，供顺序/随机切歌使用。 */
  setTracks(tracks: PlaybackTrack[]): void {
    this.tracks = tracks;
  }

  isPlaying(item: PlaybackTrack): boolean {
    return this.currentTrack !== null && this.currentTrack.key === item.key;
  }

  /** 当前正在播放/暂停的曲目，详情页用于切换歌词。 */
  getCurrentTrack(): PlaybackTrack | null {
    return this.currentTrack;
  }

  /** 更新当前曲目的封面 URL，并同步到 AVSession 通知栏/锁屏。 */
  async updateTrackCoverUrl(coverUrl: string): Promise<void> {
    const track = this.currentTrack;
    if (track === null) {
      return;
    }
    track.coverUrl = coverUrl;
    await this.updateMetadata(track);
  }

  getLoopMode(): LoopMode {
    return this.loopMode;
  }

  /** 顺序播放 -> 单曲循环 -> 随机播放 -> 顺序播放。 */
  cycleLoopMode(): void {
    if (this.loopMode === LoopMode.SEQUENCE) {
      this.loopMode = LoopMode.SINGLE;
    } else if (this.loopMode === LoopMode.SINGLE) {
      this.loopMode = LoopMode.SHUFFLE;
    } else {
      this.loopMode = LoopMode.SEQUENCE;
    }
    this.applyLoopMode();
    this.emitState();
  }

  setLoopMode(mode: LoopMode): void {
    this.loopMode = mode;
    this.applyLoopMode();
    this.emitState();
  }

  /** 下载列表行的点击行为：同一文件再次点击停止，其它文件直接播放。 */
  async toggle(item: PlaybackTrack): Promise<void> {
    if (this.currentTrack !== null && this.currentTrack.key === item.key) {
      this.stop();
      return;
    }
    await this.play(item);
  }

  /** 本地列表点击：同一首在暂停/继续之间切换，其它歌曲直接播放。 */
  async playTrack(item: PlaybackTrack): Promise<void> {
    if (this.currentTrack !== null && this.currentTrack.key === item.key) {
      await this.togglePlayPause();
      return;
    }
    await this.play(item);
  }

  async togglePlayPause(): Promise<void> {
    if (this.currentTrack === null) {
      if (this.tracks.length > 0) {
        await this.play(this.tracks[0]);
      }
      return;
    }
    if (this.playing) {
      await this.pause();
    } else {
      await this.resume();
    }
  }

  async resume(): Promise<void> {
    const player = this.player;
    if (player === null) {
      return;
    }
    const state = player.state;
    if (state === 'paused') {
      await Promise.resolve(player.play()).catch((e: Error) => {
        console.warn('resume play failed: ' + e.message);
      });
      return;
    }
    if (state === 'completed') {
      try {
        player.seek(0);
      } catch (e) {
        console.warn('seek on replay failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      }
      await Promise.resolve(player.play()).catch((e: Error) => {
        console.warn('replay failed: ' + e.message);
      });
      return;
    }
    if (state === 'prepared') {
      await Promise.resolve(player.play()).catch((e: Error) => {
        console.warn('play prepared failed: ' + e.message);
      });
    }
  }

  async pause(): Promise<void> {
    const player = this.player;
    if (player === null) {
      return;
    }
    this.playing = false;
    try {
      if (player.state === 'playing') {
        await Promise.resolve(player.pause());
      }
    } catch (e) {
      console.warn('pause failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    this.emitState();
    this.updateSessionState();
  }

  /** 播放下一首；随机模式下随机选择（只有一首时重播当前）。 */
  async playNext(): Promise<void> {
    const next = this.nextIndex(1);
    if (next < 0) {
      return;
    }
    await this.play(this.tracks[next]);
  }

  async playPrevious(): Promise<void> {
    const prev = this.nextIndex(-1);
    if (prev < 0) {
      return;
    }
    await this.play(this.tracks[prev]);
  }

  seek(positionMs: number): void {
    const player = this.player;
    if (player === null) {
      return;
    }
    const target = Math.min(Math.max(positionMs, 0), this.durationMs > 0 ? this.durationMs : positionMs);
    this.positionMs = target;
    try {
      player.seek(target);
    } catch (e) {
      console.warn('seek failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    this.emitState();
    this.updateSessionState();
  }

  /** 停止当前播放并释放资源。 */
  stop(): void {
    this.stopSessionUpdateTimer();
    this.releasePlayer();
    this.stopBackground();
    // 保留媒体会话，以便用户在播控中心重新开始播放。
    this.updateSessionState();
  }

  /** 停止向 AVSession 同步进度的定时器。 */
  private stopSessionUpdateTimer(): void {
    if (this.sessionUpdateTimer !== null) {
      clearInterval(this.sessionUpdateTimer);
      this.sessionUpdateTimer = null;
    }
  }

  private nextIndex(step: number): number {
    if (this.tracks.length === 0) {
      return -1;
    }
    if (this.tracks.length === 1) {
      return 0;
    }
    if (this.loopMode === LoopMode.SHUFFLE) {
      const current = this.currentIndex();
      let index = Math.floor(Math.random() * this.tracks.length);
      if (index === current) {
        index = (index + 1) % this.tracks.length;
      }
      return index;
    }
    const current = this.currentIndex();
    if (current < 0) {
      return 0;
    }
    const size = this.tracks.length;
    return ((current + step) % size + size) % size;
  }

  private currentIndex(): number {
    if (this.currentTrack === null) {
      return -1;
    }
    for (let i = 0; i < this.tracks.length; i++) {
      if (this.tracks[i].key === this.currentTrack.key) {
        return i;
      }
    }
    return -1;
  }

  private releasePlayer(): void {
    if (this.currentTrack !== null) {
      this.currentTrack.isPlaying = false;
      this.currentTrack = null;
    }
    this.playing = false;
    this.positionMs = 0;
    this.durationMs = 0;
    const player = this.player;
    this.player = null;
    if (player) {
      try {
        if (player.state !== 'released') {
          player.release();
        }
      } catch (e) {
        console.warn('release player failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
    this.closeFile();
    this.notifyKey();
    this.emitState();
  }

  private closeFile(): void {
    if (this.openedFile) {
      try {
        fs.closeSync(this.openedFile);
      } catch (e) {
        console.warn('close file failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      }
      this.openedFile = null;
    }
  }

  /** 解析文件路径：沙箱路径或 file:// URI 都转换为真实路径。 */
  private resolvePath(filePath: string): string {
    if (!filePath) {
      return '';
    }
    if (filePath.startsWith('file://')) {
      try {
        return new fileUri.FileUri(filePath).path;
      } catch (e) {
        console.warn('resolve file uri failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
        return '';
      }
    }
    return filePath;
  }

  private async play(item: PlaybackTrack, startPositionMs: number = 0): Promise<void> {
    const path = this.resolvePath(item.filePath);
    if (!path) {
      promptAction.showToast({ message: '文件不存在或路径无效' });
      return;
    }
    // 先停止上一个文件，但保留长时任务/会话，避免切换歌曲时反复申请。
    this.releasePlayer();

    let file: fs.File;
    try {
      file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    } catch (e) {
      console.error('open file failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      promptAction.showToast({ message: '无法打开文件' });
      return;
    }
    this.openedFile = file;
    let statSize: number = 0;
    try {
      statSize = fs.statSync(file.fd).size;
    } catch (e) {
      console.warn('stat file failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    if (statSize <= 0) {
      this.closeFile();
      promptAction.showToast({ message: '文件为空' });
      return;
    }

    try {
      const player = await media.createAVPlayer();
      this.player = player;
      player.on('stateChange', (state: media.AVPlayerState) => {
        if (state === 'initialized') {
          try {
            const rendererInfo: audio.AudioRendererInfo = {
              usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
              rendererFlags: 0
            };
            player.audioRendererInfo = rendererInfo;
          } catch (e) {
            console.warn('set audio renderer failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
          }
          player.prepare().catch((e: Error) => {
            console.warn('prepare failed: ' + e.message);
          });
        } else if (state === 'prepared') {
          if (startPositionMs > 0) {
            try {
              player.seek(Math.min(startPositionMs, Math.max(0, player.duration - 100)));
            } catch (e) {
              console.warn('seek on resume failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
            }
          }
          player.play().catch((e: Error) => {
            console.warn('play failed: ' + e.message);
          });
        } else if (state === 'playing') {
          this.playing = true;
          this.durationMs = player.duration;
          this.emitState();
          this.updateSessionState();
        } else if (state === 'paused') {
          this.playing = false;
          this.emitState();
          this.stopSessionUpdateTimer();
          this.updateSessionState();
        } else if (state === 'completed') {
          this.onCompleted();
        } else if (state === 'error') {
          promptAction.showToast({ message: '播放失败' });
          this.stop();
        }
      });
      player.on('timeUpdate', (time: number) => {
        this.positionMs = time;
        this.emitState();
        // 使用定时器以固定频率同步进度到通知栏，避免 timeUpdate 事件过于频繁导致 IPC 超时。
        if (this.sessionUpdateTimer === null && this.playing) {
          this.sessionUpdateTimer = setInterval(() => {
            this.updateSessionState();
          }, 1000);
        }
      });
      player.on('durationUpdate', (duration: number) => {
        this.durationMs = duration;
        this.emitState();
      });
      player.on('error', (err: Error) => {
        console.error('playback error: ' + JSON.stringify(err));
      });
      const descriptor: media.AVFileDescriptor = { fd: file.fd, offset: 0, length: statSize };
      this.currentTrack = item;
      item.isPlaying = true;
      this.playing = true;
      this.durationMs = 0;
      this.positionMs = startPositionMs;
      this.lastSessionUpdateMs = Date.now();
      this.notifyKey();
      this.emitState();
      await this.activateSession();
      this.startBackground();
      this.updateMetadata(item);
      player.fdSrc = descriptor;
    } catch (e) {
      console.error('create player failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      promptAction.showToast({ message: '播放器创建失败' });
      this.stop();
    }
  }

  private onCompleted(): void {
    this.playing = false;
    this.positionMs = 0;
    this.emitState();
    if (this.loopMode === LoopMode.SINGLE) {
      const player = this.player;
      if (player !== null) {
        try {
          player.seek(0);
        } catch (e) {
          console.warn('seek on single loop failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
        }
        Promise.resolve(player.play()).catch((e: Error) => {
          console.warn('single loop replay failed: ' + e.message);
        });
      }
      return;
    }
    if (this.tracks.length > 0) {
      this.playNext().catch((e: Error) => {
        console.warn('auto next failed: ' + e.message);
      });
      return;
    }
    this.stop();
  }

  private notifyKey(): void {
    const key = this.currentTrack !== null ? this.currentTrack.key : '';
    if (this.keyListener) {
      this.keyListener(key);
    }
  }

  private emitState(): void {
    if (this.stateListeners.length === 0) {
      return;
    }
    const key = this.currentTrack !== null ? this.currentTrack.key : '';
    const title = this.currentTrack !== null ? this.currentTrack.title : '';
    const singer = this.currentTrack !== null ? this.currentTrack.singer : '';
    const snapshot: PlaybackSnapshot = {
      key: key,
      title: title,
      singer: singer,
      playing: this.playing,
      positionMs: this.positionMs,
      durationMs: this.durationMs,
      loopMode: this.loopMode
    };
    for (let i = 0; i < this.stateListeners.length; i++) {
      this.stateListeners[i](snapshot);
    }
  }

  private async ensureSession(): Promise<void> {
    if (this.session !== null || this.context === null) {
      return;
    }
    try {
      const session = await avSession.createAVSession(this.context, SESSION_TAG, 'audio');
      session.on('play', () => {
        this.resume().catch((e: Error) => {
          console.warn('session play failed: ' + e.message);
        });
      });
      session.on('pause', () => {
        this.pause().catch((e: Error) => {
          console.warn('session pause failed: ' + e.message);
        });
      });
      session.on('stop', () => {
        this.stop();
      });
      session.on('playNext', () => {
        this.playNext().catch((e: Error) => {
          console.warn('session next failed: ' + e.message);
        });
      });
      session.on('playPrevious', () => {
        this.playPrevious().catch((e: Error) => {
          console.warn('session previous failed: ' + e.message);
        });
      });
      session.on('seek', (time: number) => {
        this.seek(time);
      });
      session.on('setLoopMode', (mode: avSession.LoopMode) => {
        this.setLoopMode(this.fromAvLoopMode(mode));
      });
      this.session = session;
    } catch (e) {
      console.warn('create av session failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  private async activateSession(): Promise<void> {
    await this.ensureSession();
    const session = this.session;
    if (session === null || this.sessionActivated) {
      return;
    }
    try {
      await session.activate();
      this.sessionActivated = true;
    } catch (e) {
      console.warn('activate av session failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  private async updateMetadata(item: PlaybackTrack): Promise<void> {
    const session = this.session;
    if (session === null) {
      return;
    }
    try {
      const metadata: avSession.AVMetadata = {
        assetId: item.key,
        title: item.title,
        artist: item.singer,
        album: '歌曲海下载器'
      };
      if (item.coverUrl.length > 0) {
        metadata.mediaImage = item.coverUrl;
      }
      await session.setAVMetadata(metadata);
    } catch (e) {
      console.warn('set metadata failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  private async updateSessionState(): Promise<void> {
    const session = this.session;
    if (session === null || !this.sessionActivated || this.sessionUpdating) {
      return;
    }
    this.sessionUpdating = true;
    try {
      const state: avSession.AVPlaybackState = {
        state: this.playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY :
          avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
        position: {
          elapsedTime: this.positionMs,
          updateTime: Date.now()
        },
        duration: this.durationMs,
        loopMode: this.toAvLoopMode()
      };
      await session.setAVPlaybackState(state);
    } catch (e) {
      console.warn('set playback state failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    } finally {
      this.sessionUpdating = false;
    }
  }

  private applyLoopMode(): void {
    this.updateSessionState();
  }

  private toAvLoopMode(): avSession.LoopMode {
    if (this.loopMode === LoopMode.SINGLE) {
      return avSession.LoopMode.LOOP_MODE_SINGLE;
    }
    if (this.loopMode === LoopMode.SHUFFLE) {
      return avSession.LoopMode.LOOP_MODE_SHUFFLE;
    }
    return avSession.LoopMode.LOOP_MODE_SEQUENCE;
  }

  private fromAvLoopMode(mode: avSession.LoopMode): LoopMode {
    if (mode === avSession.LoopMode.LOOP_MODE_SINGLE) {
      return LoopMode.SINGLE;
    }
    if (mode === avSession.LoopMode.LOOP_MODE_SHUFFLE) {
      return LoopMode.SHUFFLE;
    }
    return LoopMode.SEQUENCE;
  }

  /** 申请音频后台长时任务，使锁屏/切后台后继续播放。 */
  private async startBackground(): Promise<void> {
    if (this.backgroundRunning || this.context === null) {
      return;
    }
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: BUNDLE_NAME,
            abilityName: ABILITY_NAME
          }
        ],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent = await wantAgent.getWantAgent(info);
      await backgroundTaskManager.startBackgroundRunning(this.context,
        backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, agent);
      this.backgroundRunning = true;
    } catch (e) {
      console.warn('start background running failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }

  private async stopBackground(): Promise<void> {
    if (!this.backgroundRunning || this.context === null) {
      return;
    }
    this.backgroundRunning = false;
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
    } catch (e) {
      console.warn('stop background running failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
  }
}
