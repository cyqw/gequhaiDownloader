import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { GequhaiApi } from '../model/GequhaiApi';
import { SongItem } from '../model/SongItem';
import { LoopMode, PlaybackTrack } from '../model/PlaybackTrack';
import { DownloadItem, DownloadManager, DownloadState } from '../utils/DownloadManager';
import { PlaybackManager, PlaybackSnapshot } from '../utils/PlaybackManager';
import { SongMetaCache } from '../utils/SongMetaCache';
import { resolveLocalPath } from '../utils/LocalMusicScanner';
import {
  formatTime,
  LYRIC_LINE_HEIGHT,
  LyricLine,
  lyricIndexAtTime,
  parseLrc
} from '../utils/LyricUtil';

/** 本地列表跳转详情页时携带的参数。 */
class LocalPlayerParams {
  key: string = '';
  filePath: string = '';
  title: string = '';
  singer: string = '';
  songId: string = '';
  playUrl: string = '';
}

/** 本地歌曲详情页：封面、歌词与底部播放控制。 */
@Entry
@Component
struct LocalPlayer {
  @State currentKey: string = '';
  @State title: string = '';
  @State singer: string = '';
  @State coverUrl: string = '';
  @State lyricLines: LyricLine[] = [];
  @State lyricIndex: number = -1;
  @State lyricLoading: boolean = false;
  @State lyricError: string = '';
  @State playing: boolean = false;
  @State positionMs: number = 0;
  @State durationMs: number = 0;
  @State loopMode: LoopMode = LoopMode.SEQUENCE;
  /** true：封面放大、歌词只显示三行；false：歌词区域放大。 */
  @State imageExpanded: boolean = false;
  @State seeking: boolean = false;
  /** 歌词搜索对话框。 */
  @State showLyricSearch: boolean = false;
  @State lyricSearchQuery: string = '';
  @State lyricSearchResults: SongItem[] = [];
  @State lyricSearchLoading: boolean = false;

  private context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private lyricScroller: Scroller = new Scroller();
  private params: LocalPlayerParams = new LocalPlayerParams();
  private loadToken: number = 0;
  private loadingKey: string = '';

  private stateListener: (snapshot: PlaybackSnapshot) => void = (snapshot: PlaybackSnapshot): void => {
    this.playing = snapshot.playing;
    this.loopMode = snapshot.loopMode;
    this.durationMs = snapshot.durationMs;
    if (!this.seeking) {
      this.positionMs = snapshot.positionMs;
    }
    if (snapshot.key.length > 0 && snapshot.key !== this.currentKey) {
      this.currentKey = snapshot.key;
      this.title = snapshot.title;
      this.singer = snapshot.singer;
      this.loadMetaForCurrent();
    } else if (snapshot.key.length > 0) {
      this.title = snapshot.title;
      this.singer = snapshot.singer;
    }
    this.updateLyricIndex(this.positionMs);
  };

  aboutToAppear(): void {
    this.readParams();
    PlaybackManager.getInstance().addStateListener(this.stateListener);
    if (this.params.key.length > 0) {
      this.loadMeta(this.params.key, this.params.filePath, this.params.title,
        this.params.singer, this.params.songId, this.params.playUrl);
    }
  }

  aboutToDisappear(): void {
    PlaybackManager.getInstance().removeStateListener(this.stateListener);
  }

  onPageShow(): void {
    // 从其它页面返回时重新对齐一次歌词位置。
    this.updateLyricIndex(this.positionMs);
  }

  private readParams(): void {
    const raw = router.getParams() as LocalPlayerParams;
    if (!raw) {
      return;
    }
    this.params.key = raw.key ?? '';
    this.params.filePath = raw.filePath ?? '';
    this.params.title = raw.title ?? '';
    this.params.singer = raw.singer ?? '';
    this.params.songId = raw.songId ?? '';
    this.params.playUrl = raw.playUrl ?? '';
    this.currentKey = this.params.key;
    this.title = this.params.title;
    this.singer = this.params.singer;
  }

  /** 当前播放曲目变化后，重新加载对应歌词与封面。 */
  private loadMetaForCurrent(): void {
    const track = PlaybackManager.getInstance().getCurrentTrack();
    if (track === null) {
      if (this.currentKey.length > 0) {
        this.loadMeta(this.currentKey, this.params.filePath, this.params.title,
          this.params.singer, this.params.songId, this.params.playUrl);
      }
      return;
    }
    this.loadMeta(track.key, track.filePath, track.title, track.singer, '', '');
  }

  private async loadMeta(key: string, filePath: string, title: string, singer: string,
    songId: string, playUrl: string): Promise<void> {
    if (!key || this.loadingKey === key) {
      return;
    }
    this.loadingKey = key;
    const token = ++this.loadToken;
    this.coverUrl = '';
    this.lyricLines = [];
    this.lyricIndex = -1;
    this.lyricError = '';

    if (this.params.key === key) {
      this.title = title.length > 0 ? title : this.title;
      this.singer = singer.length > 0 ? singer : this.singer;
    }

    const cached = SongMetaCache.get(this.context, key);
    if (cached !== null && (cached.lrc.length > 0 || cached.coverUrl.length > 0)) {
      await this.applyMeta(cached.coverUrl, cached.lrc);
      this.loadingKey = '';
      return;
    }

    this.lyricLoading = true;
    try {
      let song: SongItem | null = null;
      if (songId.length > 0 && playUrl.length > 0) {
        song = {
          id: songId,
          title: title,
          singer: singer,
          playUrl: playUrl,
          coverUrl: ''
        };
      }
      if (song === null) {
        song = await this.findSongSource(filePath, key, title, singer);
      }
      if (token !== this.loadToken) {
        return;
      }
      if (song === null) {
        this.lyricError = '暂无歌词';
        return;
      }
      const meta = await GequhaiApi.fetchSongMeta(song);
      if (token !== this.loadToken) {
        return;
      }
      await this.applyMeta(meta.coverUrl, meta.lrc);
      if (meta.lrc.length > 0 || meta.coverUrl.length > 0) {
        SongMetaCache.put(this.context, key, meta.coverUrl, meta.lrc);
      }
      if (meta.lrc.length === 0) {
        this.lyricError = '暂无歌词';
      }
    } catch (e) {
      if (token === this.loadToken) {
        this.lyricError = '歌词加载失败';
      }
      console.warn('load local song meta failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
    } finally {
      if (token === this.loadToken) {
        this.lyricLoading = false;
        this.loadingKey = '';
      }
    }
  }

  /** 优先用下载记录定位歌曲，其次按“标题 + 歌手”搜索站点。 */
  private async findSongSource(filePath: string, key: string,
    title: string, singer: string): Promise<SongItem | null> {
    const items = DownloadManager.getInstance().getItems();
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      if (item.state !== DownloadState.COMPLETED || !item.playUrl || !item.songId) {
        continue;
      }
      if (this.sameFile(item.filePath, filePath, key)) {
        return {
          id: item.songId,
          title: item.title,
          singer: item.singer,
          playUrl: item.playUrl,
          coverUrl: ''
        };
      }
    }

    // 路径没匹配上时，允许用歌曲名/歌手匹配下载记录。
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      if (item.state === DownloadState.COMPLETED && item.playUrl && item.songId &&
        item.title === title && (singer.length === 0 || item.singer === singer)) {
        return {
          id: item.songId,
          title: item.title,
          singer: item.singer,
          playUrl: item.playUrl,
          coverUrl: ''
        };
      }
    }

    if (!title) {
      return null;
    }
    try {
      const results = await GequhaiApi.search(`${title} ${singer}`.trim(), 1);
      if (results.length === 0) {
        return null;
      }
      for (let i = 0; i < results.length; i++) {
        if (results[i].title === title && (singer.length === 0 || results[i].singer === singer)) {
          return results[i];
        }
      }
      for (let i = 0; i < results.length; i++) {
        if (results[i].title === title) {
          return results[i];
        }
      }
      return results.length === 1 ? results[0] : null;
    } catch (e) {
      console.warn('search local song meta failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      return null;
    }
  }

  private sameFile(itemPath: string, filePath: string, key: string): boolean {
    if (!itemPath) {
      return false;
    }
    if (itemPath === filePath || itemPath === key) {
      return true;
    }
    const resolvedItem = resolveLocalPath(itemPath);
    const resolvedFile = resolveLocalPath(filePath);
    return resolvedItem.length > 0 && resolvedFile.length > 0 && resolvedItem === resolvedFile;
  }

  private async applyMeta(coverUrl: string, lrc: string): Promise<void> {
    this.coverUrl = coverUrl;
    this.lyricLines = parseLrc(lrc);
    this.lyricIndex = -1;
    this.updateLyricIndex(this.positionMs);
    if (this.lyricLines.length > 0) {
      this.scrollToIndex(0);
    }
    // 同步封面到 AVSession 通知栏/锁屏，使其显示原生音乐播放器样式。
    if (coverUrl.length > 0) {
      try {
        await PlaybackManager.getInstance().updateTrackCoverUrl(coverUrl);
      } catch (e) {
        console.warn('update track cover url failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }
  }

  private updateLyricIndex(positionMs: number): void {
    if (this.lyricLines.length === 0) {
      return;
    }
    const index = lyricIndexAtTime(positionMs, this.lyricLines);
    if (index !== this.lyricIndex) {
      this.lyricIndex = index;
      this.scrollToIndex(index);
    }
  }

  private scrollToIndex(index: number): void {
    if (index < 0) {
      return;
    }
    setTimeout(() => {
      try {
        this.lyricScroller.scrollToIndex(index, true, ScrollAlign.CENTER);
      } catch (e) {
        console.warn('scroll lyric failed: ' +
          (e instanceof Error ? e.message : JSON.stringify(e)));
      }
    }, 40);
  }

  private toggleImageMode(): void {
    this.imageExpanded = !this.imageExpanded;
    setTimeout(() => {
      this.scrollToIndex(this.lyricIndex >= 0 ? this.lyricIndex : 0);
    }, 60);
  }

  /** 打开歌词搜索对话框，预填当前歌曲名+歌手。 */
  private openLyricSearch(): void {
    this.lyricSearchQuery = (this.title.length > 0 ? this.title : '') +
      (this.singer.length > 0 ? ' ' + this.singer : '');
    this.lyricSearchResults = [];
    this.lyricSearchLoading = false;
    this.showLyricSearch = true;
  }

  /** 执行歌词搜索。 */
  private async doLyricSearch(): Promise<void> {
    if (!this.lyricSearchQuery.trim()) {
      return;
    }
    this.lyricSearchLoading = true;
    try {
      const results = await GequhaiApi.search(this.lyricSearchQuery.trim(), 10);
      this.lyricSearchResults = results;
    } catch (e) {
      console.warn('lyric search failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      this.lyricSearchResults = [];
    } finally {
      this.lyricSearchLoading = false;
    }
  }

  /** 选择搜索结果，获取其歌词并缓存。 */
  private async selectLyricResult(song: SongItem): Promise<void> {
    this.showLyricSearch = false;
    this.lyricSearchLoading = true;
    try {
      const meta = await GequhaiApi.fetchSongMeta(song);
      if (meta.lrc.length > 0) {
        await this.applyMeta(meta.coverUrl.length > 0 ? meta.coverUrl : this.coverUrl, meta.lrc);
        SongMetaCache.put(this.context, this.currentKey, meta.coverUrl, meta.lrc);
      } else {
        this.lyricError = '该歌曲暂无歌词';
      }
    } catch (e) {
      console.warn('fetch lyric for selected song failed: ' +
        (e instanceof Error ? e.message : JSON.stringify(e)));
      this.lyricError = '歌词获取失败';
    } finally {
      this.lyricSearchLoading = false;
    }
  }

  private loopIcon(): Resource {
    if (this.loopMode === LoopMode.SINGLE) {
      return $r('sys.symbol.repeat_1');
    }
    if (this.loopMode === LoopMode.SHUFFLE) {
      return $r('sys.symbol.shuffle');
    }
    return $r('sys.symbol.repeat');
  }

  private loopLabel(): string {
    if (this.loopMode === LoopMode.SINGLE) {
      return '单曲循环';
    }
    if (this.loopMode === LoopMode.SHUFFLE) {
      return '随机播放';
    }
    return '顺序播放';
  }

  private onSeekChange(value: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
      this.seeking = true;
      this.positionMs = value;
      return;
    }
    this.seeking = false;
    this.positionMs = value;
    PlaybackManager.getInstance().seek(value);
  }

  @Builder
  TopBar() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.arrow_left'))
          .fontSize(22)
          .fontColor(['#333333'])
      }
      .width(40)
      .height(40)
      .backgroundColor(Color.Transparent)
      .onClick(() => {
        router.back();
      })

      Blank()

      Text('歌曲详情')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)

      Blank()

      Row()
        .width(40)
        .height(40)
    }
    .width('100%')
    .height(52)
    .padding({ left: 8, right: 8 })
  }

  @Builder
  CoverPlaceholder(size: number) {
    Column() {
      SymbolGlyph($r('sys.symbol.music'))
        .fontSize(size * 0.34)
        .fontColor(['#9AA7B4'])
    }
    .width(size)
    .height(size)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#E6ECF2')
    .borderRadius(size > 120 ? 20 : 12)
  }

  @Builder
  CoverLarge() {
    Column() {
      if (this.coverUrl.length > 0) {
        Image(this.coverUrl)
          .width(300)
          .height(300)
          .objectFit(ImageFit.Cover)
          .borderRadius(20)
          .onClick(() => {
            this.toggleImageMode();
          })
      } else {
        Stack() {
          this.CoverPlaceholder(300)
        }
        .onClick(() => {
          this.toggleImageMode();
        })
      }

      Text(this.title.length > 0 ? this.title : '未知歌曲')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 14 })
        .padding({ left: 24, right: 24 })

      Text(this.singer.length > 0 ? this.singer : '未知歌手')
        .fontSize(13)
        .fontColor('#888888')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 5 })
    }
    .width('100%')
    .padding({ top: 8 })
  }

  @Builder
  CoverCompact() {
    Row() {
      if (this.coverUrl.length > 0) {
        Image(this.coverUrl)
          .width(88)
          .height(88)
          .objectFit(ImageFit.Cover)
          .borderRadius(12)
          .onClick(() => {
            this.toggleImageMode();
          })
      } else {
        Stack() {
          this.CoverPlaceholder(88)
        }
        .onClick(() => {
          this.toggleImageMode();
        })
      }

      Column() {
        Text(this.title.length > 0 ? this.title : '未知歌曲')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.singer.length > 0 ? this.singer : '未知歌手')
          .fontSize(13)
          .fontColor('#888888')
          .margin({ top: 6 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 14 })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 6 })
  }

  @Builder
  LyricList(fixedHeight: number) {
    List({ scroller: this.lyricScroller }) {
      ForEach(this.lyricLines, (line: LyricLine, index: number) => {
        ListItem() {
          Text(line.text)
            .fontSize(index === this.lyricIndex ? 18 : 15)
            .fontWeight(index === this.lyricIndex ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(index === this.lyricIndex ? '#31C27C' : '#9AA0A6')
            .textAlign(TextAlign.Center)
            .width('100%')
            .padding({ left: 28, right: 28 })
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .height(LYRIC_LINE_HEIGHT)
      }, (line: LyricLine, index: number) => `${line.timeMs}_${index}`)
    }
    .width('100%')
    .height(fixedHeight > 0 ? fixedHeight : '100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
  }

  @Builder
  LyricArea() {
    if (this.lyricLoading) {
      if (this.imageExpanded) {
        Column() {
          LoadingProgress().width(26).height(26)
        }
        .width('100%')
        .height(LYRIC_LINE_HEIGHT * 3)
        .justifyContent(FlexAlign.Center)
      } else {
        Column() {
          LoadingProgress().width(28).height(28)
          Text('歌词加载中...')
            .fontSize(13)
            .fontColor('#999999')
            .margin({ top: 8 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
    } else if (this.lyricLines.length > 0) {
      if (this.imageExpanded) {
        this.LyricList(LYRIC_LINE_HEIGHT * 3)
      } else {
        Column() {
          this.LyricList(0)
        }
        .width('100%')
        .layoutWeight(1)
      }
    } else {
      if (this.imageExpanded) {
        Column() {
          Text(this.lyricError.length > 0 ? this.lyricError : '暂无歌词')
            .fontSize(13)
            .fontColor('#999999')
            .onClick(() => {
              this.openLyricSearch();
            })
        }
        .width('100%')
        .height(LYRIC_LINE_HEIGHT * 3)
        .justifyContent(FlexAlign.Center)
      } else {
        Column() {
          Text(this.lyricError.length > 0 ? this.lyricError : '暂无歌词')
            .fontSize(14)
            .fontColor('#999999')
            .onClick(() => {
              this.openLyricSearch();
            })
          Text('点击封面可展开歌词；长按歌词区域搜索歌词')
            .fontSize(12)
            .fontColor('#B0B6BC')
            .margin({ top: 8 })
            .onClick(() => {
              this.toggleImageMode();
            })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
    }
  }

  @Builder
  ControlBar() {
    Column() {
      Row() {
        Text(formatTime(this.positionMs))
          .fontSize(11)
          .fontColor('#999999')
          .width(44)
        Slider({
          value: this.positionMs,
          min: 0,
          max: this.durationMs > 0 ? this.durationMs : 1,
          style: SliderStyle.OutSet
        })
          .layoutWeight(1)
          .blockColor('#31C27C')
          .selectedColor('#31C27C')
          .trackColor('#DDE3EA')
          .onChange((value: number, mode: SliderChangeMode) => {
            this.onSeekChange(value, mode);
          })
        Text(formatTime(this.durationMs))
          .fontSize(11)
          .fontColor('#999999')
          .width(44)
          .textAlign(TextAlign.End)
      }
      .width('100%')

      Row() {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.loopIcon())
            .fontSize(22)
            .fontColor([this.loopMode === LoopMode.SEQUENCE ? '#4A4A4A' : '#31C27C'])
        }
        .width(48)
        .height(48)
        .backgroundColor('#F2F4F7')
        .accessibilityText(this.loopLabel())
        .onClick(() => {
          PlaybackManager.getInstance().cycleLoopMode();
        })

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.backward_end_fill'))
            .fontSize(24)
            .fontColor(['#333333'])
        }
        .width(52)
        .height(52)
        .backgroundColor('#F2F4F7')
        .accessibilityText('上一首')
        .onClick(() => {
          PlaybackManager.getInstance().playPrevious();
        })

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.playing ? $r('sys.symbol.pause') : $r('sys.symbol.play_fill'))
            .fontSize(32)
            .fontColor([Color.White])
        }
        .width(68)
        .height(68)
        .backgroundColor('#31C27C')
        .accessibilityText(this.playing ? '暂停' : '播放')
        .onClick(() => {
          PlaybackManager.getInstance().togglePlayPause();
        })

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.forward_end_fill'))
            .fontSize(24)
            .fontColor(['#333333'])
        }
        .width(52)
        .height(52)
        .backgroundColor('#F2F4F7')
        .accessibilityText('下一首')
        .onClick(() => {
          PlaybackManager.getInstance().playNext();
        })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceAround)
      .margin({ top: 4 })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 6, bottom: 14 })
    .backgroundColor(Color.White)
    .borderRadius({ topLeft: 20, topRight: 20 })
    .shadow({ radius: 14, color: '#14000000', offsetY: -2 })
  }

  build() {
    Stack() {
      Column() {
        this.TopBar()

        if (this.imageExpanded) {
          this.CoverLarge()
        } else {
          this.CoverCompact()
        }

        this.LyricArea()

        // 封面放大模式下歌词区域高度固定，用空白撑开剩余空间，保证控制栏始终贴在底部。
        if (this.imageExpanded) {
          Blank()
        }

        this.ControlBar()
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#F7F8FA')

      // 歌词搜索对话框叠加层。
      if (this.showLyricSearch) {
        Column()
          .width('100%')
          .height('100%')
          .zIndex(100)
          .alignItems(HorizontalAlign.Center)
          .justifyContent(FlexAlign.Center)
          .backgroundColor('#80000000')
          .onClick(() => {
            // 点击遮罩关闭
            this.showLyricSearch = false;
          })

        Column() {
          Text('搜索歌词')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .margin({ bottom: 12 })

          TextInput({
            placeholder: '歌曲名 歌手（如：稻香 周杰伦）',
            text: this.lyricSearchQuery
          })
            .fontSize(14)
            .width('70%')
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .backgroundColor('#FFFFFF')
            .borderRadius(8)
            .margin({ bottom: 12 })
            .onChange((value: string) => {
              this.lyricSearchQuery = value;
            })

          Button('搜索')
            .fontSize(14)
            .width('70%')
            .margin({ bottom: 12 })
            .backgroundColor('#0A59F7')
            .fontColor(Color.White)
            .onClick(() => {
              this.doLyricSearch();
            })

          if (this.lyricSearchLoading) {
            Column() {
              LoadingProgress().width(24).height(24)
              Text('搜索中...')
                .fontSize(12)
                .fontColor('#999999')
                .margin({ top: 6 })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Center)
            .margin({ bottom: 12 })
          } else if (this.lyricSearchResults.length > 0) {
            Text('搜索结果：')
              .fontSize(13)
              .fontColor('#666666')
              .width('70%')
              .margin({ bottom: 6 })
            ForEach(this.lyricSearchResults, (song: SongItem) => {
              Button(song.title + (song.singer ? ' - ' + song.singer : ''))
                .fontSize(13)
                .width('70%')
                .margin({ bottom: 4 })
                .backgroundColor('#F5F5F5')
                .fontColor('#333333')
                .onClick(() => {
                  this.selectLyricResult(song);
                })
            }, (song: SongItem) => song.id)
          } else if (!this.lyricSearchLoading && this.lyricSearchQuery.length > 0) {
            Text('未找到结果，请尝试其他关键词')
              .fontSize(12)
              .fontColor('#999999')
              .width('70%')
              .margin({ bottom: 12 })
          }

          Button('取消')
            .fontSize(14)
            .width('70%')
            .backgroundColor('#F5F5F5')
            .fontColor('#666666')
            .onClick(() => {
              this.showLyricSearch = false;
            })
        }
        .width('75%')
        .padding(24)
        .backgroundColor('#FFFFFF')
        .borderRadius(16)
        .zIndex(101)
      }
    }
    .width('100%')
    .height('100%')
  }
}
