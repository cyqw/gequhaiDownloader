import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker, fileShare } from '@kit.CoreFileKit';
import { promptAction, router } from '@kit.ArkUI';
import { media } from '@kit.MediaKit';
import { GequhaiApi } from '../model/GequhaiApi';
import { HomeData, SongItem, SongDetail } from '../model/SongItem';
import { PreferencesUtil, DOWNLOAD_TYPE_MP3, DOWNLOAD_TYPE_FLAC } from '../utils/PreferencesUtil';
import { DownloadManager, DownloadItem, DownloadState } from '../utils/DownloadManager';
import { PlaybackManager, PlaybackSnapshot } from '../utils/PlaybackManager';
import { LocalMusicScanner, resolveLocalPath } from '../utils/LocalMusicScanner';
import { LocalSong } from '../model/LocalSong';
import { LoopMode } from '../model/PlaybackTrack';
import { requestDownload } from '../utils/DownloadFlow';
import { NetworkKind } from '../utils/NetworkUtil';
import { formatDownloadPath } from '../utils/PathUtil';
import { LyricLine, parseLrc, lyricIndexAtTime, formatTime } from '../utils/LyricUtil';

@Component
struct DownloadRow {
  @ObjectLink item: DownloadItem;
  @Prop isPlaying: boolean = false;
  onAction: (item: DownloadItem) => void = () => {};
  onDelete: (item: DownloadItem) => void = () => {};

  statusText(): string {
    switch (this.item.state) {
      case DownloadState.WAITING:
        return '等待 WLAN 连接';
      case DownloadState.RESOLVING:
        return '正在解析下载链接...';
      case DownloadState.CONFIRMING:
        return '等待确认是否覆盖';
      case DownloadState.DOWNLOADING: {
        const pct = this.item.totalSize > 0 ? Math.floor(this.item.receivedSize * 100 / this.item.totalSize) : 0;
        return `${pct}%  ${this.formatSize(this.item.receivedSize)} / ${this.formatSize(this.item.totalSize)}`;
      }
      case DownloadState.PAUSED:
        return '已暂停';
      case DownloadState.COMPLETED:
        return '已完成';
      case DownloadState.FAILED:
        return this.item.errorMsg.length > 0 ? `失败：${this.item.errorMsg}` : '失败';
      default:
        return '';
    }
  }

  statusColor(): string {
    switch (this.item.state) {
      case DownloadState.COMPLETED:
        return '#2E7D32';
      case DownloadState.FAILED:
        return '#C62828';
      case DownloadState.PAUSED:
      case DownloadState.WAITING:
      case DownloadState.CONFIRMING:
        return '#E65100';
      default:
        return '#666666';
    }
  }

  actionLabel(): string {
    switch (this.item.state) {
      case DownloadState.DOWNLOADING:
      case DownloadState.RESOLVING:
      case DownloadState.CONFIRMING:
        return '暂停';
      case DownloadState.PAUSED:
      case DownloadState.WAITING:
        return '继续';
      case DownloadState.FAILED:
        return '重试';
      case DownloadState.COMPLETED:
        // 已完成条目由独立的 ✕ 删除按钮处理（带“是否删除本地文件”提示），此处不再显示重复按钮。
        return '';
      default:
        return '';
    }
  }

  formatSize(bytes: number): string {
    if (bytes <= 0) {
      return '0 B';
    }
    const kb = bytes / 1024;
    if (kb < 1024) {
      return `${kb.toFixed(1)} KB`;
    }
    const mb = kb / 1024;
    if (mb < 1024) {
      return `${mb.toFixed(1)} MB`;
    }
    return `${(mb / 1024).toFixed(2)} GB`;
  }

  formatCreatedAt(ts: number): string {
    if (!ts || ts <= 0) {
      return '';
    }
    const d = new Date(ts);
    const mm = d.getMonth() + 1;
    const dd = d.getDate();
    const hh = d.getHours();
    const mi = d.getMinutes();
    const p2 = (n: number): string => (n < 10 ? '0' + n : '' + n);
    return `${mm}-${dd} ${p2(hh)}:${p2(mi)}`;
  }

  build() {
    Row() {
      Column() {
        Text(this.item.title)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row() {
          Text(this.item.singer.length > 0 ? this.item.singer : '未知歌手')
            .fontSize(12)
            .fontColor('#888888')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.formatCreatedAt(this.item.createdAt).length > 0) {
            Text(this.formatCreatedAt(this.item.createdAt))
              .fontSize(11)
              .fontColor('#AAAAAA')
              .margin({ left: 8 })
          }
        }
        .width('100%')
        .margin({ top: 2 })
        Text(this.statusText())
          .fontSize(12)
          .fontColor(this.statusColor())
          .margin({ top: 4 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.item.state === DownloadState.DOWNLOADING || this.item.state === DownloadState.PAUSED) {
          Progress({
            value: this.item.receivedSize,
            total: this.item.totalSize > 0 ? this.item.totalSize : 1,
            type: ProgressType.Linear
          })
            .width('100%')
            .margin({ top: 6 })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.item.state === DownloadState.COMPLETED) {
        Text(this.isPlaying ? '⏸' : '▶')
          .fontSize(22)
          .fontColor(this.isPlaying ? '#31C27C' : '#666666')
          .margin({ left: 4, right: 8 })
          .onClick(() => {
            PlaybackManager.getInstance().toggle(this.item);
          })
      }

      Text(this.actionLabel())
        .fontSize(14)
        .fontColor('#007DFF')
        .margin({ left: 12 })
        .onClick(() => {
          this.onAction(this.item);
        })

      Text('✕')
        .fontSize(18)
        .fontColor('#C62828')
        .margin({ left: 12, right: 4 })
        .onClick(() => {
          this.onDelete(this.item);
        })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
  }
}

@Entry
@Component
struct Index {
  @State currentIndex: number = 0;
  @State keyword: string = '';
  @State songs: SongItem[] = [];
  @State searching: boolean = false;
  @State homeLoading: boolean = false;
  @State homeData: HomeData = { latest: [], hotKeywords: [], hotSingers: [] };
  @State downloadPath: string = '';
  @State quarkCookie: string = '';
  @State downloadType: string = DOWNLOAD_TYPE_MP3;
  @State downloadItems: DownloadItem[] = [];
  @State networkKind: NetworkKind = 'unknown';
  @State playingKey: string = '';
  @State downloadFilter: string = 'all';

  // 本地音乐页：扫描下载目录中的音频文件，并提供底部播放控制栏。
  @State localSongs: LocalSong[] = [];
  @State localLoading: boolean = false;
  @State localScanFailed: boolean = false;
  @State localPlaying: boolean = false;
  @State localPositionMs: number = 0;
  @State localDurationMs: number = 0;
  @State localCurrentKey: string = '';
  @State localCurrentTitle: string = '';
  @State localCurrentSinger: string = '';
  @State localLoopMode: LoopMode = LoopMode.SEQUENCE;
  @State localSeeking: boolean = false;
  private localListScroller: Scroller = new Scroller();

  // 搜索结果内联试听面板：同一时刻只展开一条，不跳转独立页面。
  @State expandedSongId: string = '';
  @State previewLoading: boolean = false;
  @State previewUrl: string = '';
  @State previewLyricPrev: string = '';
  @State previewLyric: string = '';
  @State previewLyricNext: string = '';
  @State previewTimeMs: number = 0;
  @State previewDurationMs: number = 0;
  @State previewPlaying: boolean = false;

  private context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private previewPlayer: media.AVPlayer | null = null;
  private previewHeaders: Record<string, string> = {};
  private previewLyricLines: LyricLine[] = [];
  private previewWantPlay: boolean = false;
  private previewSeeking: boolean = false;
  private coverLoadToken: number = 0;
  private searchInputController: TextInputController = new TextInputController();

  /** 正在下载中的任务数（含解析链接阶段），用于“下载”Tab 角标。 */
  activeDownloadCount(): number {
    let count = 0;
    for (const item of this.downloadItems) {
      if (item.state === DownloadState.DOWNLOADING || item.state === DownloadState.RESOLVING) {
        count++;
      }
    }
    return count;
  }

  filterLabel(filter: string): string {
    if (filter === 'completed') {
      return '已完成';
    }
    if (filter === 'active') {
      return '进行中';
    }
    if (filter === 'failed') {
      return '失败';
    }
    return '全部';
  }

  /** 按当前过滤条件返回下载项。 */
  filteredDownloadItems(): DownloadItem[] {
    const all = this.downloadItems;
    if (this.downloadFilter === 'all') {
      return all;
    }
    const result: DownloadItem[] = [];
    for (let i = 0; i < all.length; i++) {
      const it = all[i];
      if (this.downloadFilter === 'completed' && it.state === DownloadState.COMPLETED) {
        result.push(it);
      } else if (this.downloadFilter === 'active' && it.state !== DownloadState.COMPLETED &&
        it.state !== DownloadState.FAILED) {
        result.push(it);
      } else if (this.downloadFilter === 'failed' && it.state === DownloadState.FAILED) {
        result.push(it);
      }
    }
    return result;
  }

  /** 榜单前三名使用突出色，其余使用灰色。 */
  rankColor(index: number): string {
    if (index === 0) {
      return '#E53935';
    }
    if (index === 1) {
      return '#FB8C00';
    }
    if (index === 2) {
      return '#F9A825';
    }
    return '#9E9E9E';
  }

  aboutToAppear(): void {
    this.initSettings();
    this.loadHomeData();
    PlaybackManager.getInstance().init(this.context);
    PlaybackManager.getInstance().setStateListener((snapshot: PlaybackSnapshot) => {
      this.localPlaying = snapshot.playing;
      this.localDurationMs = snapshot.durationMs;
      if (!this.localSeeking) {
        this.localPositionMs = snapshot.positionMs;
      }
      if (snapshot.key.length > 0 && snapshot.key !== this.localCurrentKey) {
        this.localCurrentKey = snapshot.key;
        this.localCurrentTitle = snapshot.title;
        this.localCurrentSinger = snapshot.singer;
        this.localLoopMode = snapshot.loopMode;
        // 切换歌曲后，将当前播放项滚动到可见范围。
        setTimeout(() => {
          this.scrollToLocalCurrent();
        }, 50);
      } else if (snapshot.key.length > 0) {
        this.localCurrentTitle = snapshot.title;
        this.localCurrentSinger = snapshot.singer;
        this.localLoopMode = snapshot.loopMode;
      }
    });
  }

  aboutToDisappear(): void {
    this.stopPreview();
  }

  onPageShow(): void {
    this.reloadQuarkCookie();
  }

  async reloadQuarkCookie(): Promise<void> {
    try {
      if (!this.quarkCookie) {
        await PreferencesUtil.init(this.context);
      }
      this.quarkCookie = await PreferencesUtil.getQuarkCookie();
      if (this.downloadPath) {
        DownloadManager.getInstance().updateSettings(this.downloadPath, this.downloadType, this.quarkCookie);
      }
    } catch (e) {
      console.error('reload quark cookie failed: ' + JSON.stringify(e));
    }
  }

  async initSettings(): Promise<void> {
    await PreferencesUtil.init(this.context);
    const defaultPath = `${this.context.filesDir}/downloads`;
    const saved = await PreferencesUtil.getDownloadPath(defaultPath);
    this.downloadPath = saved;
    this.quarkCookie = await PreferencesUtil.getQuarkCookie();
    this.downloadType = await PreferencesUtil.getDownloadType();
    await this.activateDownloadPermission();
    try {
      if (!this.downloadPath.startsWith('file://') && !fs.accessSync(this.downloadPath)) {
        fs.mkdirSync(this.downloadPath, true);
      }
    } catch (e) {
      console.error('Failed to ensure download dir: ' + JSON.stringify(e));
    }

    const manager = DownloadManager.getInstance();
    manager.setItemsListener(() => {
      this.downloadItems = manager.getItems().slice();
    });
    manager.setNetworkListener((kind: NetworkKind) => {
      this.networkKind = kind;
    });
    PlaybackManager.getInstance().setListener((key: string) => {
      this.playingKey = key;
      if (key.length > 0) {
        // 下载列表开始播放时停止试听，避免两个播放器同时出声。
        this.stopPreview();
      }
    });
    manager.setOverwriteConfirm(async (fileName: string): Promise<boolean> => {
      const res = await promptAction.showDialog({
        title: '文件已存在',
        message: `同名文件“${fileName}”已存在。选择“覆盖并下载”将重新下载并替换该文件。`,
        buttons: [
          { text: '覆盖并下载', color: '#007DFF' },
          { text: '取消', color: '#666666' }
        ]
      });
      return res.index === 0;
    });
    await manager.init(this.context, this.downloadPath, this.downloadType, this.quarkCookie);
    this.networkKind = manager.getCurrentNetwork();
    this.downloadItems = manager.getItems().slice();
  }

  /**
   * 重新激活用户此前通过选择目录授权过的 URI 权限。
   * 选择目录时授予的是临时权限，应用重启后需要用 activatePermission 恢复，
   * 否则向该目录写入文件会失败。
   */
  async activateDownloadPermission(): Promise<void> {
    if (!this.downloadPath.startsWith('file://')) {
      return;
    }
    try {
      await fileShare.activatePermission([{
        uri: this.downloadPath,
        operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
      }]);
      console.info('activate download permission ok: ' + this.downloadPath);
    } catch (e) {
      console.warn('activate download permission failed: ' + JSON.stringify(e));
    }
  }

  /** 延迟一帧全选搜索框内容，等待输入法完成接管后再设置选择区。 */
  private selectAllSearchText(): void {
    setTimeout(() => {
      this.searchInputController.setTextSelection(0, this.keyword.length);
    }, 100);
  }

  async loadHomeData(fromRefresh: boolean = false): Promise<void> {
    if (this.homeLoading) {
      return;
    }
    this.homeLoading = true;
    try {
      const data = await GequhaiApi.fetchHomeData();
      const hasData = data.latest.length > 0 || data.hotKeywords.length > 0 || data.hotSingers.length > 0;
      if (!hasData) {
        // 刷新失败时保留已有内容，避免整个首页被错误提示替换。
        const hadData = this.homeData.latest.length > 0 || this.homeData.hotKeywords.length > 0 ||
          this.homeData.hotSingers.length > 0;
        if (!hadData) {
          this.homeData = data;
        } else if (fromRefresh) {
          promptAction.showToast({ message: '刷新失败，请检查网络后重试' });
        }
        return;
      }
      // 按板块合并：某一段偶发解析为空时，继续使用上一次的数据。
      const merged: HomeData = {
        latest: data.latest.length > 0 ? data.latest : this.homeData.latest,
        hotKeywords: data.hotKeywords.length > 0 ? data.hotKeywords : this.homeData.hotKeywords,
        hotSingers: data.hotSingers.length > 0 ? data.hotSingers : this.homeData.hotSingers
      };
      this.homeData = merged;
    } catch (e) {
      console.warn('load home data failed: ' + JSON.stringify(e));
      if (fromRefresh) {
        promptAction.showToast({ message: '刷新失败，请稍后重试' });
      }
    } finally {
      this.homeLoading = false;
    }
  }

  /** 首页关键词点击：带入搜索 Tab 并立即搜索。 */
  openSearchKeyword(keyword: string): void {
    const kw = keyword.trim();
    if (!kw) {
      return;
    }
    this.keyword = kw;
    this.currentIndex = 1;
    this.doSearch();
  }

  /** 扫描当前下载目录中的本地音频文件。 */
  scanLocalSongs(): void {
    if (this.localLoading) {
      return;
    }
    if (!this.downloadPath) {
      this.localSongs = [];
      this.localScanFailed = false;
      return;
    }
    this.localLoading = true;
    this.localScanFailed = false;
    // 延后一帧执行同步扫描，让“扫描中”状态先渲染出来。
    setTimeout(() => {
      try {
        const songs = LocalMusicScanner.scan(this.downloadPath);
        this.localSongs = songs;
        PlaybackManager.getInstance().setTracks(songs);
      } catch (e) {
        console.warn('scan local songs failed: ' + JSON.stringify(e));
        this.localSongs = [];
        this.localScanFailed = true;
      } finally {
        this.localLoading = false;
      }
    }, 30);
  }

  isLocalCurrent(song: LocalSong): boolean {
    return this.localCurrentKey.length > 0 && song.key === this.localCurrentKey;
  }

  /** 将当前播放的本地歌曲滚动到列表可见范围。 */
  private scrollToLocalCurrent(): void {
    if (this.localCurrentKey.length === 0 || this.localSongs.length === 0) {
      return;
    }
    const index = this.localSongs.findIndex((s) => s.key === this.localCurrentKey);
    if (index >= 0) {
      try {
        this.localListScroller.scrollToIndex(index, true, ScrollAlign.CENTER);
      } catch (e) {
        console.warn('scroll to local current failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
  }
  private findDownloadForLocal(song: LocalSong): DownloadItem | null {
    const songPath = resolveLocalPath(song.filePath);
    for (let i = 0; i < this.downloadItems.length; i++) {
      const item = this.downloadItems[i];
      if (item.state !== DownloadState.COMPLETED || !item.playUrl || !item.songId) {
        continue;
      }
      if (item.filePath && (item.filePath === song.filePath ||
        resolveLocalPath(item.filePath) === songPath)) {
        return item;
      }
    }
    for (let i = 0; i < this.downloadItems.length; i++) {
      const item = this.downloadItems[i];
      if (item.state === DownloadState.COMPLETED && item.playUrl && item.songId &&
        item.title === song.title && (song.singer.length === 0 || item.singer === song.singer)) {
        return item;
      }
    }
    return null;
  }

  /** 点击本地歌曲：开始播放并进入歌曲详情页。 */
  private openLocalSong(song: LocalSong): void {
    const item = this.findDownloadForLocal(song);
    const manager = PlaybackManager.getInstance();
    if (!manager.isPlaying(song)) {
      manager.playTrack(song);
    }
    router.pushUrl({
      url: 'pages/LocalPlayer',
      params: {
        key: song.key,
        filePath: song.filePath,
        title: song.title,
        singer: song.singer,
        songId: item !== null ? item.songId : '',
        playUrl: item !== null ? item.playUrl : ''
      }
    }).catch((e: Error) => {
      console.error('open local player failed: ' + e.message);
    });
  }

  localLoopIcon(): Resource {
    if (this.localLoopMode === LoopMode.SINGLE) {
      return $r('sys.symbol.repeat_1');
    }
    if (this.localLoopMode === LoopMode.SHUFFLE) {
      return $r('sys.symbol.shuffle');
    }
    return $r('sys.symbol.repeat');
  }

  localLoopLabel(): string {
    if (this.localLoopMode === LoopMode.SINGLE) {
      return '单曲循环';
    }
    if (this.localLoopMode === LoopMode.SHUFFLE) {
      return '随机播放';
    }
    return '顺序播放';
  }

  onLocalSeekChange(value: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      this.localSeeking = true;
      this.localPositionMs = value;
      return;
    }
    this.localSeeking = false;
    this.localPositionMs = value;
    PlaybackManager.getInstance().seek(value);
  }

  async doSearch(): Promise<void> {
    const kw = this.keyword.trim();
    if (!kw) {
      promptAction.showToast({ message: '请输入歌曲名' });
      return;
    }
    this.expandedSongId = '';
    this.stopPreview();
    this.searching = true;
    this.songs = [];
    const token = ++this.coverLoadToken;
    try {
      const results = await GequhaiApi.search(kw, 1);
      this.songs = results;
      if (results.length === 0) {
        promptAction.showToast({ message: '未找到结果' });
      } else {
        // 封面不阻塞搜索结果展示，逐条抓取详情页的 mp3_cover 后异步刷新列表。
        this.loadCovers(results, token);
      }
    } catch (e) {
      promptAction.showToast({ message: '搜索失败' });
    } finally {
      this.searching = false;
    }
  }

  /** 搜索结果逐条异步加载封面；搜索条件变化时自动丢弃旧结果。 */
  private async loadCovers(songs: SongItem[], token: number): Promise<void> {
    for (const song of songs) {
      if (token !== this.coverLoadToken) {
        return;
      }
      const coverUrl = await GequhaiApi.fetchCoverUrl(song);
      if (!coverUrl || token !== this.coverLoadToken) {
        continue;
      }
      const updated: SongItem[] = [];
      for (const s of this.songs) {
        const copy: SongItem = {
          id: s.id, title: s.title, singer: s.singer, playUrl: s.playUrl, coverUrl: s.coverUrl
        };
        if (s.id === song.id) {
          copy.coverUrl = coverUrl;
        }
        updated.push(copy);
      }
      this.songs = updated;
    }
  }

  networkText(): string {
    switch (this.networkKind) {
      case 'wlan':
        return 'WLAN';
      case 'mobile':
        return '移动网络';
      case 'none':
        return '无网络';
      default:
        return '网络未知';
    }
  }

  networkColor(): string {
    switch (this.networkKind) {
      case 'wlan':
        return '#2E7D32';
      case 'mobile':
        return '#E65100';
      case 'none':
        return '#C62828';
      default:
        return '#888888';
    }
  }

  /** 点击搜索结果：展开/收起内联试听面板（同一时刻只展开一条）。 */
  async toggleExpand(song: SongItem): Promise<void> {
    if (this.expandedSongId === song.id) {
      this.expandedSongId = '';
      this.stopPreview();
      return;
    }
    this.stopPreview();
    this.expandedSongId = song.id;
    this.previewUrl = '';
    this.previewHeaders = {};
    this.previewLyricPrev = '';
    this.previewLyric = '';
    this.previewLyricNext = '';
    this.previewLyricLines = [];
    this.previewTimeMs = 0;
    this.previewDurationMs = 0;
    this.previewLoading = true;
    try {
      const detail: SongDetail = await GequhaiApi.getSongDetail(song, this.quarkCookie, this.downloadType);
      if (this.expandedSongId !== song.id) {
        return;
      }
      // 详情页可能给出比搜索页更准确的封面；更新列表项后由 Image 异步加载。
      if (detail.coverUrl) {
        const updated: SongItem[] = [];
        for (const s of this.songs) {
          const copy: SongItem = {
            id: s.id, title: s.title, singer: s.singer, playUrl: s.playUrl, coverUrl: s.coverUrl
          };
          if (s.id === song.id) {
            copy.coverUrl = detail.coverUrl;
          }
          updated.push(copy);
        }
        this.songs = updated;
      }
      this.previewUrl = detail.previewUrl;
      this.previewHeaders = detail.previewHeaders;
      this.previewLyricLines = parseLrc(detail.lrc);
      this.previewLyricPrev = '';
      this.previewLyric = this.previewLyricLines.length > 0 ? this.previewLyricLines[0].text : '';
      this.previewLyricNext = this.previewLyricLines.length > 1 ? this.previewLyricLines[1].text : '';
    } catch (e) {
      console.warn('load inline preview failed: ' + JSON.stringify(e));
    } finally {
      this.previewLoading = false;
    }
  }

  /** 停止试听并释放播放器；收起面板或切换歌曲时调用。 */
  stopPreview(): void {
    this.previewWantPlay = false;
    this.previewPlaying = false;
    const player = this.previewPlayer;
    this.previewPlayer = null;
    if (player) {
      try {
        if (player.state !== 'released') {
          Promise.resolve(player.release()).catch((e: Error) => {
            console.warn('release preview player failed: ' + e.message);
          });
        }
      } catch (e) {
        console.warn('release preview player failed: ' + JSON.stringify(e));
      }
    }
    this.previewTimeMs = 0;
    this.previewDurationMs = 0;
  }

  initPreviewPlayer(): void {
    if (this.previewPlayer) {
      return;
    }
    media.createAVPlayer().then((player: media.AVPlayer) => {
      if (this.previewPlayer !== null) {
        Promise.resolve(player.release()).catch((e: Error) => {
          console.warn('release redundant player failed: ' + e.message);
        });
        return;
      }
      this.previewPlayer = player;
      player.on('stateChange', (state: media.AVPlayerState) => {
        if (state === 'initialized') {
          Promise.resolve(player.prepare()).catch((e: Error) => {
            console.error('preview prepare failed: ' + e.message);
            promptAction.showToast({ message: '试听加载失败' });
          });
          return;
        }
        if (state === 'prepared') {
          this.previewDurationMs = player.duration;
          if (this.previewWantPlay) {
            Promise.resolve(player.play()).catch((e: Error) => {
              this.previewWantPlay = false;
              console.error('preview play failed: ' + e.message);
              promptAction.showToast({ message: '播放失败' });
            });
          }
          return;
        }
        if (state === 'playing' || state === 'paused') {
          this.previewPlaying = state === 'playing';
          this.previewDurationMs = player.duration;
          this.previewTimeMs = player.currentTime;
          this.updatePreviewLyric();
          return;
        }
        if (state === 'completed') {
          this.previewPlaying = false;
          this.previewWantPlay = false;
          this.previewTimeMs = 0;
          this.updatePreviewLyric();
          return;
        }
        if (state === 'error') {
          this.previewPlaying = false;
          this.previewWantPlay = false;
          promptAction.showToast({ message: '播放失败' });
        }
      });
      player.on('timeUpdate', (time: number) => {
        if (this.previewSeeking) {
          return;
        }
        this.previewTimeMs = time;
        this.updatePreviewLyric();
      });
      player.on('durationUpdate', (duration: number) => {
        this.previewDurationMs = duration;
      });
      player.on('error', (err: Error) => {
        console.error('preview player error: ' + JSON.stringify(err));
        this.previewPlaying = false;
      });
      // 用户可能在播放器创建完成前点击了“预览”，此时继续加载音源。
      if (this.previewWantPlay && this.previewUrl) {
        this.applyPreviewSource(player);
      }
    }).catch((e: Error) => {
      console.error('create preview player failed: ' + e.message);
      this.previewWantPlay = false;
    });
  }

  /** 给处于 idle/stopped 的播放器设置试听音源。 */
  applyPreviewSource(player: media.AVPlayer): void {
    const state = player.state;
    if (state !== 'idle' && state !== 'stopped') {
      return;
    }
    if (!this.previewUrl) {
      return;
    }
    const headers: Record<string, string> = this.previewHeaders;
    if (Object.keys(headers).length > 0) {
      // 音源可能需要携带 User-Agent / Cookie 等请求头，直接用 url 会被拒绝。
      const source = media.createMediaSourceWithUrl(this.previewUrl, headers);
      Promise.resolve(player.setMediaSource(source)).catch((e: Error) => {
        this.previewWantPlay = false;
        console.error('setMediaSource failed: ' + e.message);
        promptAction.showToast({ message: '试听加载失败' });
      });
    } else {
      player.url = this.previewUrl;
    }
  }

  updatePreviewLyric(): void {
    if (this.previewLyricLines.length === 0) {
      return;
    }
    const idx = lyricIndexAtTime(this.previewTimeMs, this.previewLyricLines);
    if (idx >= 0 && idx < this.previewLyricLines.length) {
      this.previewLyricPrev = idx > 0 ? this.previewLyricLines[idx - 1].text : '';
      this.previewLyric = this.previewLyricLines[idx].text;
      this.previewLyricNext = idx + 1 < this.previewLyricLines.length ? this.previewLyricLines[idx + 1].text : '';
    }
  }

  async togglePreview(): Promise<void> {
    if (!this.previewUrl) {
      promptAction.showToast({
        message: this.previewLoading ? '试听地址加载中，请稍后再试' : '暂无可用试听地址'
      });
      return;
    }
    if (this.previewPlaying) {
      this.previewWantPlay = false;
      if (this.previewPlayer) {
        await this.previewPlayer.pause();
      }
      return;
    }
    // 试听与下载列表的文件播放互斥。
    PlaybackManager.getInstance().stop();
    this.previewWantPlay = true;
    const player = this.previewPlayer;
    if (!player) {
      this.initPreviewPlayer();
      return;
    }
    if (player.state === 'error' || player.state === 'released') {
      Promise.resolve(player.release()).catch((e: Error) => {
        console.warn('release broken preview player failed: ' + e.message);
      });
      this.previewPlayer = null;
      this.initPreviewPlayer();
      return;
    }
    const state = player.state;
    if (state === 'idle' || state === 'stopped') {
      this.applyPreviewSource(player);
      return;
    }
    if (state === 'completed') {
      player.seek(0);
    }
    if (state === 'prepared' || state === 'paused' || state === 'completed' || state === 'playing') {
      await Promise.resolve(player.play()).catch((e: Error) => {
        this.previewWantPlay = false;
        console.error('preview play failed: ' + e.message);
        promptAction.showToast({ message: '播放失败' });
      });
      return;
    }
    this.previewWantPlay = false;
    promptAction.showToast({ message: '播放器状态异常，请重试' });
  }

  onPreviewSeekChange(value: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      this.previewSeeking = true;
      this.previewTimeMs = value;
      this.updatePreviewLyric();
      return;
    }
    this.previewSeeking = false;
    this.previewTimeMs = value;
    if (this.previewPlayer && this.previewDurationMs > 0) {
      this.previewPlayer.seek(Math.min(Math.max(value, 0), this.previewDurationMs));
    }
    this.updatePreviewLyric();
  }

  async onInlineDownload(song: SongItem): Promise<void> {
    await requestDownload(song, this.downloadPath);
  }

  /**
   * 下载列表中条目的操作按钮：
   * - 下载中/解析中 -> 暂停
   * - 已完成 -> 删除
   * - 等待/暂停/失败 -> 继续（移动网络下先确认是否使用移动数据）
   */
  async onItemAction(item: DownloadItem): Promise<void> {
    const manager = DownloadManager.getInstance();
    if (item.state === DownloadState.DOWNLOADING || item.state === DownloadState.RESOLVING ||
      item.state === DownloadState.CONFIRMING) {
      await manager.pauseItem(item);
      return;
    }
    const kind = manager.getNetworkKind();
    if (kind === 'mobile' && !item.allowMobile) {
      const res = await promptAction.showDialog({
        title: '移动网络提示',
        message: '当前正在使用移动网络，是否使用移动网络下载？',
        buttons: [
          { text: '使用移动网络下载', color: '#007DFF' },
          { text: '取消', color: '#666666' }
        ]
      });
      if (res.index === 0) {
        await manager.resumeWithMobile(item);
      }
      return;
    }
    if (item.state === DownloadState.FAILED) {
      await manager.retryItem(item);
    } else {
      await manager.resumeItem(item);
    }
  }

  /** 删除任务：先询问是否同时删除本地文件。 */
  async onDeleteItem(item: DownloadItem): Promise<void> {
    const res = await promptAction.showDialog({
      title: '删除下载任务',
      message: '是否同时删除已下载的本地文件？',
      buttons: [
        { text: '删除文件并移除', color: '#C62828' },
        { text: '仅移除记录', color: '#666666' },
        { text: '取消', color: '#007DFF' }
      ]
    });
    if (res.index === 2) {
      return;
    }
    DownloadManager.getInstance().removeItem(item, res.index === 0);
  }

  async savePath(): Promise<void> {
    const path = this.downloadPath.trim();
    if (!path) {
      promptAction.showToast({ message: '路径不能为空' });
      return;
    }
    try {
      if (!path.startsWith('file://') && !fs.accessSync(path)) {
        fs.mkdirSync(path, true);
      }
    } catch (e) {
      // 对于URI或无权限路径，可能无法直接校验/创建，仍允许保存
      console.warn('ensure download dir failed: ' + JSON.stringify(e));
    }
    this.downloadPath = path;
    await PreferencesUtil.setDownloadPath(path);
    DownloadManager.getInstance().updateSettings(this.downloadPath, this.downloadType, this.quarkCookie);
    promptAction.showToast({ message: '保存成功' });
  }

  async selectDownloadType(type: string): Promise<void> {
    this.downloadType = type;
    await PreferencesUtil.setDownloadType(type);
    DownloadManager.getInstance().updateSettings(this.downloadPath, this.downloadType, this.quarkCookie);
    promptAction.showToast({ message: `下载类型已设为 ${type.toUpperCase()}` });
  }

  async pickDownloadDirectory(): Promise<void> {
    try {
      const documentPicker = new picker.DocumentViewPicker(this.context);
      const result = await documentPicker.select({ selectMode: picker.DocumentSelectMode.FOLDER });
      if (result && result.length > 0) {
        this.downloadPath = result[0];
        await PreferencesUtil.setDownloadPath(this.downloadPath);
        try {
          await fileShare.persistPermission([{
            uri: this.downloadPath,
            operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
          }]);
          console.info('persist download permission ok: ' + this.downloadPath);
        } catch (e) {
          console.warn('persist download permission failed: ' + JSON.stringify(e));
        }
        DownloadManager.getInstance().updateSettings(this.downloadPath, this.downloadType, this.quarkCookie);
        promptAction.showToast({ message: '已选择下载目录' });
      }
    } catch (e) {
      console.error('pick directory error: ' + JSON.stringify(e));
      promptAction.showToast({ message: '选择目录失败' });
    }
  }

  async openQuarkAuth(): Promise<void> {
    try {
      await router.pushUrl({ url: 'pages/QuarkAuth' });
    } catch (e) {
      console.error('open quark auth failed: ' + JSON.stringify(e));
      promptAction.showToast({ message: '打开夸克登录页面失败' });
    }
  }

  @Builder
  ExpandedPreview(song: SongItem) {
    Column() {
      Row() {
        Blank()
          .layoutWeight(1)

        Button(this.previewPlaying ? '暂停' : '预览')
          .width(58)
          .height(28)
          .fontSize(13)
          .padding(0)
          .backgroundColor('#31C27C')
          .onClick(() => {
            this.togglePreview();
          })
        Button('下载')
          .width(58)
          .height(28)
          .fontSize(13)
          .padding(0)
          .margin({ left: 8 })
          .backgroundColor('#007DFF')
          .onClick(() => {
            this.onInlineDownload(song);
          })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 4, bottom: 2 })

      if (this.previewLoading) {
        LoadingProgress().width(18).height(18).margin({ left: 12, bottom: 2 })
      }

      Row() {
        Slider({
          value: this.previewTimeMs,
          min: 0,
          max: this.previewDurationMs > 0 ? this.previewDurationMs : 1,
          style: SliderStyle.OutSet
        })
          .layoutWeight(1)
          .height(20)
          .onChange((value: number, mode: SliderChangeMode) => {
            this.onPreviewSeekChange(value, mode);
          })
        Text(`${formatTime(this.previewTimeMs)} / ${formatTime(this.previewDurationMs)}`)
          .fontSize(11)
          .fontColor('#888888')
          .margin({ left: 8 })
      }
      .width('100%')
      .padding({ left: 12, right: 12 })

      Column() {
        if (this.previewLyricPrev.length > 0) {
          Text(this.previewLyricPrev)
            .fontSize(11)
            .fontColor('#999999')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .height(18)
            .textAlign(TextAlign.Center)
        }
        if (this.previewLyric.length > 0) {
          Text(this.previewLyric)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor('#31C27C')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .height(18)
            .textAlign(TextAlign.Center)
        }
        if (this.previewLyricNext.length > 0) {
          Text(this.previewLyricNext)
            .fontSize(11)
            .fontColor('#999999')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .height(18)
            .textAlign(TextAlign.Center)
        }
      }
      .width('100%')
      .padding({ left: 12, right: 12, bottom: 6 })
    }
    .width('100%')
  }

  @Builder
  LatestSearchCard() {
    Column() {
      Text('最新搜索')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor('#222222')
        .width('100%')

      if (this.homeData.latest.length === 0) {
        Text('暂无数据')
          .fontSize(13)
          .fontColor('#999999')
          .margin({ top: 10 })
      } else {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.homeData.latest, (kw: string) => {
            Text(kw)
              .fontSize(12)
              .fontColor('#2F5D9A')
              .backgroundColor('#EDF4FF')
              .borderRadius(14)
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .margin({ right: 8, bottom: 8 })
              .maxLines(1)
              .onClick(() => {
                this.openSearchKeyword(kw);
              })
          }, (kw: string, index: number) => `latest_${index}_${kw}`)
        }
        .width('100%')
        .margin({ top: 6 })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 14, right: 14, top: 12, bottom: 4 })
    .backgroundColor(Color.White)
    .borderRadius(12)
    .margin({ left: 12, right: 12, top: 4 })
  }

  @Builder
  RankingCard(title: string, items: string[], keyPrefix: string) {
    Column() {
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor('#222222')
        .width('100%')
        .margin({ bottom: 4 })

      if (items.length === 0) {
        Text('暂无数据')
          .fontSize(13)
          .fontColor('#999999')
          .margin({ top: 8 })
      } else {
        ForEach(items, (kw: string, index: number) => {
          Row() {
            Text(`${index + 1}`)
              .fontSize(12)
              .fontColor(this.rankColor(index))
              .fontWeight(index < 3 ? FontWeight.Bold : FontWeight.Normal)
              .width(18)
              .textAlign(TextAlign.Center)
            Text(kw)
              .fontSize(13)
              .fontColor('#333333')
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ left: 4 })
          }
          .width('100%')
          .height(32)
          .onClick(() => {
            this.openSearchKeyword(kw);
          })
        }, (kw: string, index: number) => `${keyPrefix}_${index}_${kw}`)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 10, right: 10, top: 12, bottom: 8 })
    .backgroundColor(Color.White)
    .borderRadius(12)
    .layoutWeight(1)
    .margin({ left: 4, right: 4, top: 12 })
  }

  @Builder
  HomeTab() {
    Column() {
      Row() {
        Text('首页')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
        Blank()
        Text(this.homeLoading ? '加载中' : '刷新')
          .fontSize(13)
          .fontColor(this.homeLoading ? '#999999' : '#0A59F7')
          .onClick(() => {
            if (!this.homeLoading) {
              this.loadHomeData(true);
            }
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 8 })

      Scroll() {
        Column() {
          if (this.homeLoading && this.homeData.latest.length === 0) {
            Column() {
              LoadingProgress().width(40).height(40)
              Text('正在加载首页数据...')
                .fontSize(13)
                .fontColor('#888888')
                .margin({ top: 10 })
            }
            .width('100%')
            .margin({ top: 60 })
          } else if (this.homeData.latest.length === 0 && this.homeData.hotKeywords.length === 0 &&
            this.homeData.hotSingers.length === 0) {
            Text('首页数据加载失败，点击重试')
              .fontSize(14)
              .fontColor('#0A59F7')
              .margin({ top: 60 })
              .onClick(() => {
                this.loadHomeData();
              })
          } else {
            this.LatestSearchCard()
            Row() {
              this.RankingCard('大家都在搜', this.homeData.hotKeywords, 'hot')
              this.RankingCard('热门歌手榜', this.homeData.hotSingers, 'singer')
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
            .padding({ left: 8, right: 8 })
          }
        }
        .width('100%')
        .padding({ bottom: 24 })
      }
      .layoutWeight(1)
      .width('100%')
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F7FA')
  }

  @Builder
  SearchTab() {
    Column() {
      Row() {
        TextInput({ placeholder: '输入歌曲名搜索', text: this.keyword, controller: this.searchInputController })
          .layoutWeight(1)
          .height(40)
          .onFocus(() => {
            // 搜索框获得焦点时全选，输入新关键词可直接覆盖旧内容。
            this.selectAllSearchText();
          })
          .onClick(() => {
            // 已聚焦状态下再次点击也应全选，避免只追加到旧关键词末尾。
            this.selectAllSearchText();
          })
          .onChange((value: string) => {
            this.keyword = value;
          })
          .onSubmit(() => {
            this.doSearch();
          })
        Button(this.searching ? '搜索中' : '搜索')
          .height(40)
          .margin({ left: 8 })
          .enabled(!this.searching)
          .onClick(() => {
            this.doSearch();
          })
      }
      .width('100%')
      .padding(12)

      if (this.searching) {
        LoadingProgress().width(40).height(40).margin({ top: 20 })
      }

      if (!this.searching && this.songs.length === 0) {
        Text('在上方输入歌曲名进行搜索，点击列表项展开试听面板')
          .fontSize(14)
          .fontColor('#888888')
          .margin({ top: 24 })
      }

      List() {
        ForEach(this.songs, (item: SongItem) => {
          ListItem() {
            Column() {
              Row() {
                if (item.coverUrl.length > 0) {
                  Image(item.coverUrl)
                    .width(40)
                    .height(40)
                    .borderRadius(6)
                    .objectFit(ImageFit.Cover)
                    .syncLoad(false)
                    .alt($r('app.media.startIcon'))
                } else {
                  Image($r('app.media.startIcon'))
                    .width(40)
                    .height(40)
                    .borderRadius(6)
                    .syncLoad(false)
                }

                Column() {
                  Text(item.title)
                    .fontSize(16)
                    .fontWeight(FontWeight.Medium)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(item.singer || '未知歌手')
                    .fontSize(13)
                    .fontColor('#666666')
                    .margin({ top: 4 })
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .margin({ left: 10 })
              }
              .width('100%')
              .padding({ left: 12, right: 12, top: 10, bottom: 10 })
              .onClick(() => {
                this.toggleExpand(item);
              })

              if (this.expandedSongId === item.id) {
                this.ExpandedPreview(item)
              }
            }
            .width('100%')
            .backgroundColor(this.expandedSongId === item.id ? '#F0F8F4' : '#FFFFFF')
          }
        // key 中包含封面地址：异步封面到达后强制重建 Image 节点，确保图片刷新。
        }, (item: SongItem) => `${item.id}_${item.coverUrl}`)
      }
      .layoutWeight(1)
      .width('100%')
      .divider({ strokeWidth: 0.5, color: '#E5E5E5', startMargin: 12, endMargin: 12 })
      // 内容不足一屏时也允许上滑/下滑回弹，满足滑动到边界时的反馈动效要求。
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    }
    .width('100%')
    .height('100%')
  }

  // 统一 Tab 项文字样式：字号 13，未选中 #999999，选中 #0A59F7。
  @Builder
  TabBarLabel(label: string, active: boolean) {
    Text(label)
      .fontSize(13)
      .fontColor(active ? '#0A59F7' : '#999999')
      .fontWeight(active ? FontWeight.Medium : FontWeight.Normal)
  }

  @Builder
  DownloadTabBar() {
    Row() {
      if (this.activeDownloadCount() > 0) {
        Badge({
          value: `${this.activeDownloadCount()}`,
          position: BadgePosition.RightTop,
          style: {
            badgeSize: 16,
            badgeColor: '#F44336',
            fontSize: 10
          }
        }) {
          this.TabBarLabel('下载', this.currentIndex === 2)
        }
      } else {
        this.TabBarLabel('下载', this.currentIndex === 2)
      }
    }
    .alignItems(VerticalAlign.Center)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  DownloadTab() {
    Column() {
      Row() {
        Text('下载列表')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
        Blank()
        Text(this.networkText())
          .fontSize(13)
          .fontColor(this.networkColor())
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 8 })

      Row() {
        ForEach(['all', 'completed', 'active', 'failed'], (filter: string) => {
          Text(this.filterLabel(filter))
            .fontSize(13)
            .fontColor(this.downloadFilter === filter ? '#FFFFFF' : '#555555')
            .backgroundColor(this.downloadFilter === filter ? '#31C27C' : '#EEEEEE')
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .borderRadius(16)
            .margin({ right: 8 })
            .onClick(() => {
              this.downloadFilter = filter;
            })
        }, (filter: string) => filter)
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 8 })

      if (this.filteredDownloadItems().length === 0) {
        Text(this.downloadItems.length === 0
          ? '暂无下载任务，在“搜索”页点击歌曲即可加入下载列表'
          : '该分类下暂无任务')
          .fontSize(14)
          .fontColor('#888888')
          .margin({ top: 40, left: 16, right: 16 })
          .textAlign(TextAlign.Center)
          .width('100%')
      } else {
        List() {
          ForEach(this.filteredDownloadItems(), (item: DownloadItem) => {
            ListItem() {
              DownloadRow({
                item: item,
                isPlaying: this.playingKey === item.key,
                onAction: (it: DownloadItem) => {
                  this.onItemAction(it);
                },
                onDelete: (it: DownloadItem) => {
                  this.onDeleteItem(it);
                }
              })
            }
          }, (item: DownloadItem) => item.key)
        }
        .layoutWeight(1)
        .width('100%')
        .divider({ strokeWidth: 0.5, color: '#E5E5E5', startMargin: 12, endMargin: 12 })
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  LocalControlBar() {
    Column() {
      Row() {
        Text(formatTime(this.localPositionMs))
          .fontSize(11)
          .fontColor('#999999')
          .width(44)
        Slider({
          value: this.localPositionMs,
          min: 0,
          max: this.localDurationMs > 0 ? this.localDurationMs : 1,
          style: SliderStyle.OutSet
        })
          .layoutWeight(1)
          .onChange((value: number, mode: SliderChangeMode) => {
            this.onLocalSeekChange(value, mode);
          })
        Text(formatTime(this.localDurationMs))
          .fontSize(11)
          .fontColor('#999999')
          .width(44)
          .textAlign(TextAlign.End)
      }
      .width('100%')
      .margin({ top: 4 })

      Row() {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.localLoopIcon())
            .fontSize(20)
            .fontColor([this.localLoopMode === LoopMode.SEQUENCE ? '#4A4A4A' : '#31C27C'])
        }
        .width(40)
        .height(40)
        .backgroundColor('#EDF4FF')
        .accessibilityText(this.localLoopLabel())
        .onClick(() => {
          PlaybackManager.getInstance().cycleLoopMode();
        })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.backward_end_fill'))
            .fontSize(20)
            .fontColor(['#333333'])
        }
        .width(40)
        .height(40)
        .backgroundColor('#F2F4F7')
        .accessibilityText('上一首')
        .onClick(() => {
          PlaybackManager.getInstance().playPrevious();
        })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.localPlaying ? $r('sys.symbol.pause') : $r('sys.symbol.play_fill'))
            .fontSize(28)
            .fontColor([Color.White])
        }
        .width(52)
        .height(52)
        .backgroundColor('#31C27C')
        .accessibilityText(this.localPlaying ? '暂停' : '播放')
        .onClick(() => {
          PlaybackManager.getInstance().togglePlayPause();
        })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.forward_end_fill'))
            .fontSize(20)
            .fontColor(['#333333'])
        }
        .width(40)
        .height(40)
        .backgroundColor('#F2F4F7')
        .accessibilityText('下一首')
        .onClick(() => {
          PlaybackManager.getInstance().playNext();
        })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceAround)
      .margin({ top: 6 })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .backgroundColor(Color.White)
    .border({ width: { top: 0.5 }, color: '#E5E5E5' })
  }

  @Builder
  LocalTab() {
    Column() {
      Row() {
        Text('本地音乐')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
        Blank()
        Text(this.localLoading ? '扫描中' : '刷新')
          .fontSize(13)
          .fontColor(this.localLoading ? '#999999' : '#0A59F7')
          .onClick(() => {
            if (!this.localLoading) {
              this.scanLocalSongs();
            }
          })
        Text(`${this.localSongs.length} 首`)
          .fontSize(13)
          .fontColor('#888888')
          .margin({ left: 12 })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 8 })

      if (this.localLoading && this.localSongs.length === 0) {
        Column() {
          LoadingProgress().width(36).height(36)
          Text('正在扫描本地音乐...')
            .fontSize(13)
            .fontColor('#888888')
            .margin({ top: 8 })
        }
        .width('100%')
        .margin({ top: 40 })
      } else if (this.localScanFailed) {
        Text('读取目录失败，请到“我的”页重新选择目录授权')
          .fontSize(14)
          .fontColor('#C62828')
          .width('100%')
          .padding(16)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.scanLocalSongs();
          })
      } else if (this.localSongs.length === 0) {
        Text('当前下载目录下没有音频文件\n可在“搜索”页下载歌曲，或在“我的”页更换目录')
          .fontSize(14)
          .fontColor('#888888')
          .width('100%')
          .padding(16)
          .textAlign(TextAlign.Center)
          .margin({ top: 40 })
      } else {
        List({ scroller: this.localListScroller }) {
          ForEach(this.localSongs, (song: LocalSong) => {
            ListItem() {
              Row() {
                Column() {
                  Text(song.title)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(song.singer.length > 0 ? song.singer : '未知歌手')
                    .fontSize(12)
                    .fontColor('#888888')
                    .margin({ top: 3 })
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                if (this.isLocalCurrent(song)) {
                  SymbolGlyph(this.localPlaying ? $r('sys.symbol.pause_circle_fill') : $r('sys.symbol.play_circle_fill'))
                    .fontSize(20)
                    .fontColor(['#31C27C'])
                    .width(36)
                } else {
                  Row().width(36)
                }
              }
              .width('100%')
              .padding({ left: 16, right: 12, top: 10, bottom: 10 })
              .backgroundColor(this.isLocalCurrent(song) ? '#F0F8F4' : '#FFFFFF')
              .onClick(() => {
                this.openLocalSong(song);
              })
            }
          }, (song: LocalSong) => song.key)
        }
        .layoutWeight(1)
        .width('100%')
        .divider({ strokeWidth: 0.5, color: '#E5E5E5', startMargin: 16, endMargin: 16 })
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      }

      if (this.localCurrentKey.length > 0) {
        // 空列表/加载中时用空白撑开，保证控制栏始终贴在底部。
        if (this.localSongs.length === 0) {
          Blank()
        }
        this.LocalControlBar()
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  MyTab() {
    Scroll() {
      Column() {
        Text('下载设置')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .margin({ top: 20, bottom: 16, left: 16 })
          .width('100%')

        Text('下载保存路径')
          .fontSize(14)
          .fontColor('#666666')
          .margin({ left: 16, bottom: 8 })
          .width('100%')

        Text(formatDownloadPath(this.downloadPath))
          .fontSize(13)
          .fontColor('#333333')
          .margin({ left: 16, right: 16, bottom: 12 })
          .width('100%')

        Button('选择目录')
          .margin({ left: 16, right: 16, top: 4 })
          .width('90%')
          .onClick(() => {
            this.pickDownloadDirectory();
          })

        Text('下载文件类型')
          .fontSize(14)
          .fontColor('#666666')
          .margin({ left: 16, right: 16, top: 20, bottom: 8 })
          .width('100%')

        Row() {
          Select([{ value: DOWNLOAD_TYPE_MP3 }, { value: DOWNLOAD_TYPE_FLAC }])
            .selected(this.downloadType === DOWNLOAD_TYPE_FLAC ? 1 : 0)
            .value(this.downloadType)
            .font({ size: 16 })
            .width(160)
            .onSelect((index: number, value: string) => {
              const type = value === DOWNLOAD_TYPE_FLAC ? DOWNLOAD_TYPE_FLAC : DOWNLOAD_TYPE_MP3;
              this.selectDownloadType(type);
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16 })

        Text('默认下载 mp3；若所选类型无可用音源，将自动下载另一种可用类型。')
          .fontSize(12)
          .fontColor('#999999')
          .margin({ left: 16, right: 16, top: 8 })
          .width('100%')

        Text('夸克网盘登录（大文件下载需要）')
          .fontSize(14)
          .fontColor('#666666')
          .margin({ left: 16, right: 16, top: 20, bottom: 8 })
          .width('100%')

        Text(this.quarkCookie ? '已登录夸克网盘，可下载超过 50MB 的大文件' : '未登录夸克网盘，超过 50MB 的大文件需先登录')
          .fontSize(13)
          .fontColor(this.quarkCookie ? '#2E7D32' : '#888888')
          .margin({ left: 16, right: 16, bottom: 12 })
          .width('100%')

        Button('登录夸克网盘')
          .margin({ left: 16, right: 16, top: 4 })
          .width('90%')
          .onClick(() => {
            this.openQuarkAuth();
          })

        Text('说明：在搜索页输入歌曲名搜索，点击列表中的条目即可展开试听面板，选择下载或试听。超过 50MB 的大文件需先登录夸克网盘。默认路径为应用沙箱下载目录。')
          .fontSize(13)
          .fontColor('#888888')
          .margin({ left: 16, right: 16, top: 20 })
          .width('100%')

        Text('数据来源：https://www.gequhai.com/')
          .fontSize(12)
          .fontColor('#999999')
          .margin({ left: 16, right: 16, top: 12 })
          .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .scrollBar(BarState.Off)
  }

  @Builder
  TabBarHome() {
    this.TabBarLabel('首页', this.currentIndex === 0)
  }

  @Builder
  TabBarSearch() {
    this.TabBarLabel('搜索', this.currentIndex === 1)
  }

  @Builder
  TabBarDownload() {
    this.DownloadTabBar()
  }

  @Builder
  TabBarLocal() {
    this.TabBarLabel('本地', this.currentIndex === 3)
  }

  @Builder
  TabBarMy() {
    this.TabBarLabel('我的', this.currentIndex === 4)
  }

  build() {
    Tabs({ barPosition: BarPosition.End, index: this.currentIndex }) {
      TabContent() {
        this.HomeTab()
      }
      .tabBar(this.TabBarHome)

      TabContent() {
        this.SearchTab()
      }
      .tabBar(this.TabBarSearch)

      TabContent() {
        this.DownloadTab()
      }
      .tabBar(this.TabBarDownload)

      TabContent() {
        this.LocalTab()
      }
      .tabBar(this.TabBarLocal)

      TabContent() {
        this.MyTab()
      }
      .tabBar(this.TabBarMy)
    }
    .onChange((index: number) => {
      this.currentIndex = index;
      if (index === 0 && this.homeData.latest.length === 0 && !this.homeLoading) {
        this.loadHomeData();
      }
      if (index === 3) {
        this.scanLocalSongs();
      }
    })
    .edgeEffect(EdgeEffect.Spring)
    .width('100%')
    .height('100%')
  }
}
