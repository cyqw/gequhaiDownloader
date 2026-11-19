import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';

/** 本地缓存的歌曲元信息。 */
export interface CachedSongMeta {
  coverUrl: string;
  lrc: string;
  updatedAt: number;
}

function hashKey(key: string): string {
  let hash = 0;
  for (let i = 0; i < key.length; i++) {
    hash = ((hash << 5) - hash + key.charCodeAt(i)) | 0;
  }
  return `${(hash >>> 0).toString(16)}_${key.length}`;
}

/**
 * 以文件路径/歌曲 id 为键，把歌词与封面缓存到应用沙箱。
 * 首次进入歌曲详情页时联网抓取，之后直接读取本地缓存。
 */
export class SongMetaCache {
  private static cacheDir(context: common.UIAbilityContext): string {
    const dir = `${context.filesDir}/song_meta`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      console.warn('create song meta cache dir failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    return dir;
  }

  static get(context: common.UIAbilityContext, key: string): CachedSongMeta | null {
    if (!key) {
      return null;
    }
    const filePath = `${SongMetaCache.cacheDir(context)}/${hashKey(key)}.json`;
    try {
      if (!fs.accessSync(filePath)) {
        return null;
      }
      const text = fs.readTextSync(filePath);
      const parsed = JSON.parse(text) as CachedSongMeta;
      if (parsed && typeof parsed.lrc === 'string') {
        return parsed;
      }
    } catch (e) {
      console.warn('read song meta cache failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    }
    return null;
  }

  static put(context: common.UIAbilityContext, key: string, coverUrl: string, lrc: string): void {
    if (!key) {
      return;
    }
    const filePath = `${SongMetaCache.cacheDir(context)}/${hashKey(key)}.json`;
    const data: CachedSongMeta = {
      coverUrl: coverUrl,
      lrc: lrc,
      updatedAt: Date.now()
    };
    let file: fs.File | null = null;
    try {
      file = fs.openSync(filePath,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, JSON.stringify(data));
    } catch (e) {
      console.warn('write song meta cache failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (e) {
          console.warn('close song meta cache failed: ' +
            (e instanceof Error ? e.message : JSON.stringify(e)));
        }
      }
    }
  }
}
