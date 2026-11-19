import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { LocalSong } from '../model/LocalSong';

const AUDIO_EXTENSIONS: string[] = ['mp3', 'flac', 'm4a', 'aac', 'wav', 'ogg', 'opus'];

/** 把应用沙箱路径或 file:// URI 转换为文件系统可访问的路径。 */
export function resolveLocalPath(path: string): string {
  if (!path) {
    return '';
  }
  if (path.startsWith('file://')) {
    try {
      return new fileUri.FileUri(path).path;
    } catch (e) {
      console.warn('resolve local path failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      return '';
    }
  }
  return path;
}

function extensionOf(fileName: string): string {
  const dot = fileName.lastIndexOf('.');
  return dot >= 0 ? fileName.substring(dot + 1).toLowerCase() : '';
}

/**
 * 递归扫描下载目录，列出所有音频文件。
 * 扫描失败（如权限被回收）时抛出异常，由界面提示用户重新选择目录授权。
 */
export class LocalMusicScanner {
  static scan(directory: string): LocalSong[] {
    const root = resolveLocalPath(directory);
    if (!root) {
      return [];
    }
    const result: LocalSong[] = [];
    const entries: string[] = fs.listFileSync(root, { recursion: true });
    for (let i = 0; i < entries.length; i++) {
      let relative = entries[i];
      if (relative.startsWith('/')) {
        relative = relative.substring(1);
      }
      const fileName = relative.substring(relative.lastIndexOf('/') + 1);
      if (AUDIO_EXTENSIONS.indexOf(extensionOf(fileName)) < 0) {
        continue;
      }
      const fullPath = `${root}/${relative}`;
      try {
        const stat = fs.statSync(fullPath);
        if (stat.isDirectory()) {
          continue;
        }
        result.push(new LocalSong(fullPath, fileName, stat.size, stat.mtime));
      } catch (e) {
        console.warn('stat local song failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
    result.sort((a: LocalSong, b: LocalSong): number => b.modifiedTime - a.modifiedTime);
    return result;
  }
}
