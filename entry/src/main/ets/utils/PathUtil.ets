/** 文件管理中用户存储的根路径。 */
const USER_ROOT = '/storage/Users/currentUser';

/** 去掉 file:// 协议头与 authority，并做百分号解码。 */
function normalizePath(path: string): string {
  let raw = path.trim();
  if (raw.startsWith('file://')) {
    // 形如 file://<authority>/<path>，丢弃协议头与 authority，保留从首个 '/' 开始的部分
    raw = raw.substring('file://'.length);
    const slash = raw.indexOf('/');
    raw = slash >= 0 ? raw.substring(slash) : '/' + raw;
  }
  try {
    raw = decodeURIComponent(raw);
  } catch (e) {
    // 解码失败时保留原字符串
  }
  return raw;
}

/** 去掉结尾多余的斜杠（保留根斜杠）。 */
function trimTrailingSlash(path: string): string {
  let s = path;
  while (s.length > 1 && s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/**
 * 把下载保存路径转换成展示文本，避免直接显示 file:// 开头的原始 URI。
 * 目录名称保持与选择目录时一致，不做中文映射。
 *
 * 例如：
 *  - file://docs/storage/Users/currentUser/Download          -> 内部存储/Download
 *  - file://docs/storage/Users/currentUser/Download/歌曲海     -> 内部存储/Download/歌曲海
 *  - /data/storage/el2/base/haps/entry/files/downloads        -> 应用内部存储/downloads
 *  - 未设置                                                    -> 未设置
 */
export function formatDownloadPath(path: string): string {
  if (!path || path.trim().length === 0) {
    return '未设置';
  }
  const p = trimTrailingSlash(normalizePath(path));

  // 应用沙箱路径
  if (p.startsWith('/data/storage/')) {
    const filesIdx = p.indexOf('/files');
    if (filesIdx >= 0) {
      const rest = p.substring(filesIdx + '/files'.length);
      return `应用内部存储${rest}`;
    }
    return '应用内部存储';
  }

  // 文件管理中的用户存储
  if (p === USER_ROOT) {
    return '内部存储';
  }
  if (p.startsWith(USER_ROOT + '/')) {
    return `内部存储/${p.substring(USER_ROOT.length + 1)}`;
  }
  if (p.startsWith('/storage/')) {
    return `内部存储/${p.substring('/storage/'.length)}`;
  }

  // 其它情况直接返回去掉协议后的路径
  return p;
}
