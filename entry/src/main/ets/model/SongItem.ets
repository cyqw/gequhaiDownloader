export interface SongItem {
  id: string;
  title: string;
  singer: string;
  playUrl: string;
  coverUrl: string;
}

/** 歌曲详情页数据：封面、预览地址、带时间轴的歌词。 */
export interface SongDetail {
  id: string;
  title: string;
  singer: string;
  playUrl: string;
  coverUrl: string;
  previewUrl: string;
  lrc: string;
  previewHeaders: Record<string, string>;
}

/** 歌曲元信息：封面与 LRC 歌词，用于本地歌曲详情页。 */
export interface SongMeta {
  coverUrl: string;
  lrc: string;
}

export interface DownloadInfo {
  url: string;
  isQuarkShare: boolean;
  quarkShareUrl: string;
  fileNameHint?: string;
  errorHint?: string;
  downloadHeaders?: Record<string, string>;
}

/** 首页运营数据：最新搜索、大家都在搜、热门歌手榜。 */
export interface HomeData {
  latest: string[];
  hotKeywords: string[];
  hotSingers: string[];
}
