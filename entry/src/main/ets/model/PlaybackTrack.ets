/** 播放器可播放的曲目：下载列表条目与本地扫描歌曲都实现该结构。 */
export interface PlaybackTrack {
  key: string;
  filePath: string;
  title: string;
  singer: string;
  coverUrl: string;
  isPlaying: boolean;
}

/** 本地播放循环模式。 */
export enum LoopMode {
  /** 单曲循环。 */
  SINGLE = 'single',
  /** 顺序播放。 */
  SEQUENCE = 'sequence',
  /** 随机播放。 */
  SHUFFLE = 'shuffle'
}
