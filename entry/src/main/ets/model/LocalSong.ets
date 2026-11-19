import { PlaybackTrack } from './PlaybackTrack';

/** 从文件名解析标题与歌手：优先使用 "标题 - 歌手" 格式。 */
function parseSongName(fileName: string): string[] {
  const dot = fileName.lastIndexOf('.');
  const base = dot > 0 ? fileName.substring(0, dot) : fileName;
  let separator = base.lastIndexOf(' - ');
  if (separator < 0) {
    separator = base.lastIndexOf('-');
  }
  if (separator > 0) {
    const title = base.substring(0, separator).trim();
    const singer = base.substring(separator + (base.substring(separator, separator + 3) === ' - ' ? 3 : 1)).trim();
    if (title.length > 0) {
      return [title, singer];
    }
  }
  return [base.trim().length > 0 ? base.trim() : fileName, ''];
}

/** 下载目录中扫描到的一首本地歌曲。 */
export class LocalSong implements PlaybackTrack {
  key: string = '';
  filePath: string = '';
  fileName: string = '';
  title: string = '';
  singer: string = '';
  size: number = 0;
  modifiedTime: number = 0;
  coverUrl: string = '';
  isPlaying: boolean = false;

  constructor(filePath: string, fileName: string, size: number, modifiedTime: number) {
    this.filePath = filePath;
    this.fileName = fileName;
    this.key = filePath;
    this.size = size;
    this.modifiedTime = modifiedTime;
    const parsed = parseSongName(fileName);
    this.title = parsed[0];
    this.singer = parsed[1];
  }
}
