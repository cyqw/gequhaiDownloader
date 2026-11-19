import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { QuarkParser } from '../utils/QuarkParser';
import { DownloadInfo, HomeData, SongDetail, SongItem, SongMeta } from './SongItem';

const BASE_URL: string = 'https://www.gequhai.com';
const UA: string = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36';

function decodeHtmlEntities(text: string): string {
  return text
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'");
}

/**
 * 从首页 HTML 的指定板块中提取搜索关键词。
 * 板块起始标记到下一个板块标记之间，每个 /search?s= 链接就是一个关键词。
 */
function extractSectionKeywords(html: string, startMarker: string, endMarker: string): string[] {
  const result: string[] = [];
  const start = html.indexOf(startMarker);
  if (start < 0) {
    return result;
  }
  let end = html.length;
  if (endMarker.length > 0) {
    const found = html.indexOf(endMarker, start + startMarker.length);
    if (found >= 0) {
      end = found;
    }
  }
  const section = html.substring(start, end);
  const re = /<a[^>]*href=["']\/search\?s=[^"']*["'][^>]*>([\s\S]*?)<\/a>/gi;
  let match: RegExpExecArray | null;
  while ((match = re.exec(section)) !== null) {
    const keyword = decodeHtmlEntities(match[1].replace(/<[^>]+>/g, '')).trim();
    if (keyword.length > 0) {
      result.push(keyword);
    }
  }
  return result;
}

/** 延时工具：首页请求失败后稍等再重试，避免瞬间连续请求。 */
function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}

function tryDecodeQuarkUrl(encoded: string): string {
  if (!encoded) {
    return '';
  }
  try {
    const normalized = encoded.replace(/#/g, 'H').replace(/%/g, 'S');
    const base64Helper = new util.Base64Helper();
    const bytes = base64Helper.decodeSync(normalized);
    const decoder = util.TextDecoder.create('utf-8');
    const decoded = decoder.decodeToString(bytes);
    if (decoded.startsWith('http://') || decoded.startsWith('https://')) {
      return decoded;
    }
  } catch (e) {
    console.warn('decode quark url failed: ' + JSON.stringify(e));
  }
  return '';
}

function extractWindowVar(html: string, name: string): string {
  const re1 = new RegExp(`window\\.${name}\\s*=\\s*['\\\"]([^'\\\"]*)['\\\"]`);
  const m1 = html.match(re1);
  if (m1) {
    return m1[1];
  }
  const re2 = new RegExp(`window\\.${name}\\s*=\\s*(-?\\d+)`);
  const m2 = html.match(re2);
  if (m2) {
    return m2[1];
  }
  return '';
}

/**
 * 在页面提供的两种音源之间按用户选择的类型挑选：
 * - mp3  -> mp3_extra_url（高品质 MP3）
 * - flac -> mp3_extra_url2（无损 FLAC）
 * 当所选类型不存在时，回退到另一种可用类型；两者都没有时返回空字符串。
 */
export function pickQuarkShareUrl(mp3Share: string, flacShare: string, fileType: string): string {
  if (fileType === 'flac') {
    return flacShare || mp3Share;
  }
  return mp3Share || flacShare;
}

/**
 * 从响应头收集 Set-Cookie 的 name=value 片段。
 * 站点 /api/music 会校验详情页下发的 PHPSESSID：浏览器自动携带 Cookie，
 * 而 ArkTS http 模块没有 Cookie jar，必须手动透传，否则返回 {"code":403,"msg":"访问异常"}。
 */
function collectResponseCookies(header: Record<string, string>): string {
  const pairs: string[] = [];
  const keys: string[] = Object.keys(header);
  for (const key of keys) {
    if (key.toLowerCase() !== 'set-cookie') {
      continue;
    }
    const raw: Object = header[key];
    let text: string = '';
    if (typeof raw === 'string') {
      text = raw;
    } else if (Array.isArray(raw)) {
      text = (raw as string[]).join(',');
    } else {
      continue;
    }
    const segments: string[] = text.split(',');
    for (const segment of segments) {
      const kv: string = segment.split(';')[0].trim();
      const eq: number = kv.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const name: string = kv.substring(0, eq).trim();
      const value: string = kv.substring(eq + 1).trim();
      let exists: boolean = false;
      for (const pair of pairs) {
        if (pair.startsWith(name + '=')) {
          exists = true;
          break;
        }
      }
      if (!exists && name.length > 0) {
        pairs.push(name + '=' + value);
      }
    }
  }
  return pairs.join('; ');
}

/** 合并两次 Cookie 片段；同名 Cookie 以新值为准。 */
function mergeCookies(existing: string, incoming: string): string {
  const values = new Map<string, string>();
  const sources: string[] = [existing, incoming];
  for (let i = 0; i < sources.length; i++) {
    const source = sources[i];
    if (!source) {
      continue;
    }
    const pairs = source.split(';');
    for (let j = 0; j < pairs.length; j++) {
      const pair = pairs[j].trim();
      const eq = pair.indexOf('=');
      if (eq > 0) {
        values.set(pair.substring(0, eq), pair);
      }
    }
  }
  const merged: string[] = [];
  values.forEach((value: string) => {
    merged.push(value);
  });
  return merged.join('; ');
}

/** 站点会下发反爬挑战 Cookie，保存后在后续请求中透传。 */
let sessionCookie: string = '';

function rememberResponseCookies(header: Object | undefined): void {
  if (!header) {
    return;
  }
  try {
    const incoming = collectResponseCookies(header as Record<string, string>);
    if (incoming) {
      sessionCookie = mergeCookies(sessionCookie, incoming);
    }
  } catch (e) {
    console.warn('remember cookies failed: ' +
      (e instanceof Error ? e.message : JSON.stringify(e)));
  }
}

function attachSessionCookie(options: http.HttpRequestOptions): void {
  if (!sessionCookie) {
    return;
  }
  let header: Record<string, string>;
  if (options.header) {
    header = options.header as Record<string, string>;
  } else {
    header = {};
    options.header = header;
  }
  const existing = header['Cookie'];
  header['Cookie'] = existing && existing.length > 0
    ? mergeCookies(sessionCookie, existing)
    : sessionCookie;
}

/**
 * 统一发送 HTTP 请求：携带会话 Cookie；遇到站点的 403 挑战时
 * 先保存响应下发的 Cookie，再原样重试一次。
 */
async function requestWithCookies(httpRequest: http.HttpRequest, url: string,
  options: http.HttpRequestOptions): Promise<http.HttpResponse> {
  const siteRequest = url.indexOf('gequhai.com') >= 0;
  if (siteRequest) {
    attachSessionCookie(options);
  }
  let resp = await httpRequest.request(url, options);
  if (!siteRequest) {
    return resp;
  }
  rememberResponseCookies(resp.header);
  if (resp.responseCode === 403) {
    attachSessionCookie(options);
    resp = await httpRequest.request(url, options);
    rememberResponseCookies(resp.header);
  }
  return resp;
}

/**
 * 从详情页 HTML 中抽取 id 为 targetId 的 div 的纯文本，
 * 并把 <br> 转换为换行（与站点 jQuery 的 .text() 行为一致）。
 */
function extractDivText(html: string, targetId: string): string {
  const re = new RegExp(`<div[^>]*id=["']${targetId}["'][^>]*>([\\s\\S]*?)<\\/div>`, 'i');
  const m = html.match(re);
  if (!m) {
    return '';
  }
  let text = m[1]
    .replace(/<br\s*\/?>/gi, '\n')
    .replace(/<[^>]+>/g, '')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'");
  return text.trim();
}

/** 把站点返回的相对封面地址补全为可加载的绝对地址。 */
function normalizeCoverUrl(url: string): string {
  if (!url) {
    return '';
  }
  if (url.startsWith('//')) {
    return `https:${url}`;
  }
  if (url.startsWith('/')) {
    return `${BASE_URL}${url}`;
  }
  return url.startsWith('http') ? url : `${BASE_URL}/${url}`;
}

export class GequhaiApi {
  /** 单次请求首页并解析三段榜单数据。 */
  private static async fetchHomeDataOnce(attempt: number): Promise<HomeData> {
    const data: HomeData = { latest: [], hotKeywords: [], hotSingers: [] };
    const httpRequest = http.createHttp();
    try {
      // 附加时间戳绕过可能存在的 CDN/本地缓存，避免刷新拿到旧的空页面。
      const url = `${BASE_URL}/?_t=${Date.now()}`;
      const resp = await requestWithCookies(httpRequest, url, {
        method: http.RequestMethod.GET,
        header: {
          'User-Agent': UA,
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'zh-CN,zh;q=0.9',
          'Cache-Control': 'no-cache',
          'Referer': BASE_URL
        },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 15000
      });
      if (resp.responseCode !== 200) {
        console.warn(`Gequhai home HTTP ${resp.responseCode} (attempt ${attempt})`);
        return data;
      }
      const html = resp.result as string;
      data.latest = extractSectionKeywords(html, '最新搜索', '大家都在搜');
      data.hotKeywords = extractSectionKeywords(html, '大家都在搜', '热门歌手榜');
      data.hotSingers = extractSectionKeywords(html, '热门歌手榜', '');
      return data;
    } catch (e) {
      console.error(`Gequhai home error (attempt ${attempt}): ` + JSON.stringify(e));
      return data;
    } finally {
      httpRequest.destroy();
    }
  }

  /**
   * 抓取首页的最新搜索、大家都在搜、热门歌手榜。
   * 网络偶发失败时自动重试，仍有数据缺失则返回最后一次结果。
   */
  static async fetchHomeData(): Promise<HomeData> {
    const maxAttempts: number = 3;
    let last: HomeData = { latest: [], hotKeywords: [], hotSingers: [] };
    for (let attempt = 0; attempt < maxAttempts; attempt++) {
      const data = await GequhaiApi.fetchHomeDataOnce(attempt);
      if (data.latest.length > 0 || data.hotKeywords.length > 0 || data.hotSingers.length > 0) {
        return data;
      }
      last = data;
      if (attempt < maxAttempts - 1) {
        await sleep(600 * (attempt + 1));
      }
    }
    return last;
  }

  /**
   * 只抓取详情页里的 mp3_cover，供搜索列表异步加载封面使用。
   * 不请求试听接口，避免为每条结果触发额外的 /api/music 或夸克解析。
   */
  static async fetchCoverUrl(song: SongItem): Promise<string> {
    const httpRequest = http.createHttp();
    try {
      const resp = await requestWithCookies(httpRequest, song.playUrl, {
        method: http.RequestMethod.GET,
        header: {
          'User-Agent': UA,
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'zh-CN,zh;q=0.9',
          'Referer': BASE_URL
        },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 10000
      });
      if (resp.responseCode === 200) {
        const cover = extractWindowVar(resp.result as string, 'mp3_cover');
        if (!cover) {
          return '';
        }
        if (cover.startsWith('//')) {
          return `https:${cover}`;
        }
        if (cover.startsWith('/')) {
          return `${BASE_URL}${cover}`;
        }
        return cover.startsWith('http') ? cover : `${BASE_URL}/${cover}`;
      }
    } catch (e) {
      console.warn('fetch cover failed: ' + JSON.stringify(e));
    } finally {
      httpRequest.destroy();
    }
    return '';
  }

  /**
   * 只抓取歌曲详情页的封面与歌词，不解析试听/下载直链。
   * 本地歌曲详情页首次进入时调用，并把结果写入本地缓存。
   */
  static async fetchSongMeta(song: SongItem): Promise<SongMeta> {
    const meta: SongMeta = { coverUrl: '', lrc: '' };
    const httpRequest = http.createHttp();
    try {
      const resp = await requestWithCookies(httpRequest, song.playUrl, {
        method: http.RequestMethod.GET,
        header: {
          'User-Agent': UA,
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'zh-CN,zh;q=0.9',
          'Referer': BASE_URL
        },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 12000,
        readTimeout: 12000
      });
      if (resp.responseCode === 200) {
        const html = resp.result as string;
        meta.coverUrl = normalizeCoverUrl(extractWindowVar(html, 'mp3_cover'));
        meta.lrc = extractDivText(html, 'content-lrc2');
      } else {
        console.warn(`fetch song meta HTTP ${resp.responseCode}`);
      }
    } catch (e) {
      console.warn('fetch song meta failed: ' + (e instanceof Error ? e.message : JSON.stringify(e)));
    } finally {
      httpRequest.destroy();
    }
    return meta;
  }

  /**
   * 获取歌曲详情：封面、试听地址、带时间轴的 LRC 歌词。
   * 试听地址来自站点 /api/music（与播放页 APlayer 一致）；
   * 若该接口不可用，则尝试用直链解析结果作为预览源。
   */
  static async getSongDetail(song: SongItem, quarkCookie: string = '', fileType: string = 'mp3'): Promise<SongDetail> {
    const detail: SongDetail = {
      id: song.id,
      title: song.title,
      singer: song.singer,
      playUrl: song.playUrl,
      coverUrl: '',
      previewUrl: '',
      lrc: '',
      previewHeaders: {}
    };
    const httpRequest = http.createHttp();
    let pageHtml = '';
    let playId = '';
    let mp3Type = '0';
    let pageCookie = '';
    try {
      const resp = await requestWithCookies(httpRequest, song.playUrl, {
        method: http.RequestMethod.GET,
        header: {
          'User-Agent': UA,
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'zh-CN,zh;q=0.9',
          'Referer': BASE_URL
        },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 15000
      });
      if (resp.responseCode !== 200) {
        console.warn(`fetch song detail page HTTP ${resp.responseCode}`);
      }
      if (resp.responseCode === 200) {
        pageHtml = resp.result as string;
        if (resp.header) {
          pageCookie = collectResponseCookies(resp.header as Record<string, string>);
        }
        detail.coverUrl = extractWindowVar(pageHtml, 'mp3_cover');
        playId = extractWindowVar(pageHtml, 'play_id');
        const typeVal = extractWindowVar(pageHtml, 'mp3_type');
        if (typeVal) {
          mp3Type = typeVal;
        }
        detail.lrc = extractDivText(pageHtml, 'content-lrc2');
      }
    } catch (e) {
      const err = e as Error;
      console.warn(`fetch song detail page failed: ${err.name} ${err.message}`);
    }

    // 站点试听接口：POST /api/music，参数 id=play_id&type=mp3_type。
    if (playId) {
      try {
        const apiResp = await requestWithCookies(httpRequest, `${BASE_URL}/api/music`, {
          method: http.RequestMethod.POST,
          header: {
            'Accept': 'application/json, text/javascript, */*; q=0.01',
            'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
            'User-Agent': UA,
            'X-Requested-With': 'http',
            'X-Custom-Header': 'Key',
            'Origin': BASE_URL,
            'Referer': song.playUrl,
            'Cookie': pageCookie
          },
          extraData: `id=${encodeURIComponent(playId)}&type=${encodeURIComponent(mp3Type)}`,
          expectDataType: http.HttpDataType.STRING,
          connectTimeout: 15000,
          readTimeout: 15000
        });
        if (apiResp.responseCode === 200) {
          const obj = JSON.parse(apiResp.result as string) as Record<string, Object>;
          const code = obj['code'] as number;
          const data = obj['data'] as Record<string, Object>;
          const url = code === 200 && data && data['url'] ? (data['url'] as string) : '';
          if (url && url.startsWith('http')) {
            detail.previewUrl = url;
            detail.previewHeaders = {
              'User-Agent': UA,
              'Referer': 'https://pan.quark.cn/'
            };
          }
        }
      } catch (e) {
        const err = e as Error;
        console.warn(`fetch preview url failed: ${err.name} ${err.message}`);
      }
    }
    httpRequest.destroy();

    // 试听接口不可用时的兜底：用下载直链作为预览源。
    if (!detail.previewUrl) {
      try {
        const info = await GequhaiApi.getDownloadInfo(song.playUrl, song.id, quarkCookie, fileType);
        if (info.url && info.url.startsWith('http')) {
          detail.previewUrl = info.url;
          if (info.downloadHeaders) {
            detail.previewHeaders = info.downloadHeaders;
          }
        }
      } catch (e) {
        console.warn('fallback preview url failed: ' + JSON.stringify(e));
      }
    }
    return detail;
  }

  static async search(keyword: string, page: number = 1): Promise<SongItem[]> {
    const httpRequest = http.createHttp();
    const encoded = encodeURIComponent(keyword);
    // 站点搜索入口已改为 /search?s=<关键词>（旧的 /s/<关键词> 现在返回 301 跳转）。
    let url = `${BASE_URL}/search?s=${encoded}`;
    if (page > 1) {
      url = `${url}&page=${page}`;
    }
    try {
      let resp = await requestWithCookies(httpRequest, url, {
        method: http.RequestMethod.GET,
        header: {
          'User-Agent': UA,
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'zh-CN,zh;q=0.9',
          'Referer': BASE_URL
        },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 15000
      });
      // 兼容站点再次调整入口：跟随 301/302 的 location 再请求一次。
      if (resp.responseCode === 301 || resp.responseCode === 302) {
        const location = resp.header['location'] as string;
        if (location && location.startsWith('http')) {
          resp = await requestWithCookies(httpRequest, location, {
            method: http.RequestMethod.GET,
            header: {
              'User-Agent': UA,
              'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
              'Accept-Language': 'zh-CN,zh;q=0.9',
              'Referer': BASE_URL
            },
            expectDataType: http.HttpDataType.STRING,
            connectTimeout: 15000,
            readTimeout: 15000
          });
        }
      }
      if (resp.responseCode !== 200) {
        console.warn(`Gequhai search HTTP ${resp.responseCode}`);
        return [];
      }
      const html = resp.result as string;
      return GequhaiApi.parseSearchHtml(html);
    } catch (e) {
      console.error('Gequhai search error: ' + JSON.stringify(e));
      return [];
    } finally {
      httpRequest.destroy();
    }
  }

  private static parseSearchHtml(html: string): SongItem[] {
    const results: SongItem[] = [];
    const tableMatch = html.match(/<table[^>]*id=["']myTables["'][\s\S]*?<tbody>([\s\S]*?)<\/tbody>/i);
    if (!tableMatch) {
      return results;
    }
    const tbody = tableMatch[1];
    const rowRegex = /<tr[\s\S]*?<\/tr>/gi;
    const rows = tbody.match(rowRegex) || [];
    for (const row of rows) {
      const tdRegex = /<td[^>]*>([\s\S]*?)<\/td>/gi;
      const tds: string[] = [];
      let m: RegExpExecArray | null;
      while ((m = tdRegex.exec(row)) !== null) {
        tds.push(m[1]);
      }
      if (tds.length < 3) {
        continue;
      }
      const linkMatch = tds[1].match(/<a[^>]*href=["']([^"']+)["'][^>]*>([\s\S]*?)<\/a>/i);
      if (!linkMatch) {
        continue;
      }
      const href = linkMatch[1];
      const title = decodeHtmlEntities(linkMatch[2].replace(/<[^>]+>/g, '').trim());
      const singer = decodeHtmlEntities(tds[2].replace(/<[^>]+>/g, '').trim());
      const idMatch = href.match(/\/play\/(\d+)/);
      const id = idMatch ? idMatch[1] : '';
      const playUrl = href.startsWith('http') ? href : `${BASE_URL}${href}`;
      // 搜索行中的封面图交给 Image 异步加载；站点可能返回相对地址或协议相对地址。
      let coverUrl = '';
      const imgMatch = row.match(/<img[^>]+src=["']([^"']+)["'][^>]*>/i);
      if (imgMatch && imgMatch[1]) {
        coverUrl = decodeHtmlEntities(imgMatch[1] as string);
        if (coverUrl.startsWith('//')) {
          coverUrl = `https:${coverUrl}`;
        } else if (coverUrl.startsWith('/')) {
          coverUrl = `${BASE_URL}${coverUrl}`;
        } else if (!coverUrl.startsWith('http')) {
          coverUrl = `${BASE_URL}/${coverUrl}`;
        }
      }
      if (id && title) {
        results.push({ id, title, singer, playUrl, coverUrl });
      }
    }
    return results;
  }

  static async getDownloadInfo(playUrl: string, id: string, quarkCookie: string = '', fileType: string = 'mp3'): Promise<DownloadInfo> {
    const httpRequest = http.createHttp();
    let quarkShareUrl = '';
    try {
      let mp3Type = '0';
      let pageHtml = '';
      try {
        const pageResp = await requestWithCookies(httpRequest, playUrl, {
          method: http.RequestMethod.GET,
          header: {
            'User-Agent': UA,
            'Referer': BASE_URL
          },
          expectDataType: http.HttpDataType.STRING,
          connectTimeout: 15000,
          readTimeout: 15000
        });
        if (pageResp.responseCode === 200) {
          pageHtml = pageResp.result as string;
          const typeVal = extractWindowVar(pageHtml, 'mp3_type');
          if (typeVal) {
            mp3Type = typeVal;
          }
          const q1 = tryDecodeQuarkUrl(extractWindowVar(pageHtml, 'mp3_extra_url'));
          const q2 = tryDecodeQuarkUrl(extractWindowVar(pageHtml, 'mp3_extra_url2'));
          // 页面提供两种音源：mp3_extra_url = 高品质MP3，mp3_extra_url2 = 无损FLAC。
          // 按用户选择的类型优先，若该类型不存在则回退到另一种可用类型。
          quarkShareUrl = pickQuarkShareUrl(q1, q2, fileType);
          if (!quarkShareUrl) {
            const qMatch = pageHtml.match(/https?:\/\/pan\.quark\.cn\/s\/[A-Za-z0-9_-]+/);
            if (qMatch) {
              quarkShareUrl = qMatch[0];
            }
          }
        }
      } catch (e) {
        console.warn('Failed to fetch play page: ' + JSON.stringify(e));
      }

      // 1) Try direct download URL from api/music
      try {
        const apiResp = await requestWithCookies(httpRequest, `${BASE_URL}/api/music`, {
          method: http.RequestMethod.POST,
          header: {
            'Accept': 'application/json, text/javascript, */*; q=0.01',
            'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
            'User-Agent': UA,
            'X-Requested-With': 'Http',
            'X-Custom-Header': 'Key',
            'Origin': BASE_URL,
            'Referer': playUrl
          },
          extraData: `id=${encodeURIComponent(id)}&type=${encodeURIComponent(mp3Type)}`,
          expectDataType: http.HttpDataType.STRING,
          connectTimeout: 15000,
          readTimeout: 15000
        });
        if (apiResp.responseCode === 200) {
          const body = apiResp.result as string;
          const obj = JSON.parse(body) as Record<string, Object>;
          const data = obj['data'] as Record<string, Object>;
          const url = data && data['url'] ? (data['url'] as string) : '';
          if (url && url.startsWith('http') && url.indexOf('pan.quark.cn/s/') < 0) {
            return { url, isQuarkShare: false, quarkShareUrl };
          }
          if (url && url.indexOf('pan.quark.cn') >= 0 && !quarkShareUrl) {
            quarkShareUrl = url;
          }
        }
      } catch (e) {
        console.warn('api/music failed: ' + JSON.stringify(e));
      }

      // 2) Fallback: try appData fields that may contain direct URLs
      if (pageHtml) {
        const candidates: string[] = [
          extractWindowVar(pageHtml, 'mp3_url'),
          extractWindowVar(pageHtml, 'play_url'),
          extractWindowVar(pageHtml, 'url')
        ];
        for (const c of candidates) {
          if (c && c.startsWith('http') && c.indexOf('pan.quark.cn/s/') < 0) {
            return { url: c, isQuarkShare: false, quarkShareUrl };
          }
        }
      }

      // 3) Quark share detected: resolve to a direct download url (guest endpoint needs no cookie)
      if (quarkShareUrl) {
        try {
          const resolved = await QuarkParser.resolveShare(quarkShareUrl, quarkCookie);
          if (resolved.downloadUrl) {
            console.info('Quark resolved: ' + resolved.fileName + ', size=' + resolved.size);
            const headers: Record<string, string> = {
              'User-Agent': resolved.userAgent,
              'Referer': 'https://pan.quark.cn/'
            };
            if (resolved.cookie && resolved.cookie.length > 0) {
              headers['Cookie'] = resolved.cookie;
            }
            return {
              url: resolved.downloadUrl,
              isQuarkShare: false,
              quarkShareUrl,
              fileNameHint: resolved.fileName,
              downloadHeaders: headers
            };
          }
        } catch (e) {
          let msg = e instanceof Error ? e.message : JSON.stringify(e);
          if (msg === 'QUARK_AUTH_EXPIRED' || msg.indexOf('QUARK_AUTH_EXPIRED') >= 0) {
            msg = '夸克登录已过期，请到“我的”页面重新登录夸克网盘后重试';
          }
          console.warn('Quark resolve failed: ' + msg);
          return { url: '', isQuarkShare: true, quarkShareUrl, errorHint: msg };
        }
        return { url: '', isQuarkShare: true, quarkShareUrl, errorHint: '夸克链接解析失败' };
      }
      return { url: '', isQuarkShare: false, quarkShareUrl: '' };
    } catch (e) {
      const msg = e instanceof Error ? e.message : JSON.stringify(e);
      console.error('Gequhai getDownloadInfo error: ' + msg);
      return { url: '', isQuarkShare: false, quarkShareUrl };
    } finally {
      httpRequest.destroy();
    }
  }

  // Compatibility helper
  static async getDownloadUrl(playUrl: string, id: string, quarkCookie: string = '', fileType: string = 'mp3'): Promise<string> {
    const info = await GequhaiApi.getDownloadInfo(playUrl, id, quarkCookie, fileType);
    return info.url;
  }
}
