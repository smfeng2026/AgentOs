// Gemma 4 E2B：摄像头 + 语音的端侧多模态助手，以及文本 / 音频 / 图片 / 视频四个能力页。
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { display, window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LoadConfig, MediaInput, ModelInfo, TurnRequest, TurnStats } from 'libgemma.so';
import { AppIcon } from '../components/AppIcon';
import { ChatMessage, Mode, Phase, VideoFrame, formatBytes, formatDuration, modeLabel } from '../model/ChatModels';
import { GemmaEngine, GemmaError } from '../model/GemmaEngine';
import { MMPROJ_FILE, MODEL_FILE, ModelFiles } from '../model/ModelFiles';
import { AudioRecorder, RecorderCallbacks } from '../services/AudioRecorder';
import { CameraService } from '../services/CameraService';
import { MediaPlayer } from '../services/MediaPlayer';
import { MediaService, PickedAudio } from '../services/MediaService';
import { DownloadStatus, MIRROR_BASES, MODEL_TOTAL_BYTES, ModelDownloader } from '../services/ModelDownloader';
import { SpeechService } from '../services/SpeechService';

const DOMAIN: number = 0x0001;
const TAG: string = 'GemmaLens';

const SYSTEM_PROMPT: string = '你是 Gemma 4 E2B，一个运行在手机端的视觉与语音助手。' +
  '直接给出最终回答，不要输出思考过程、分析步骤或草稿。' +
  '回答要简洁、口语化，适合直接语音播报；看不清或不确定时直说，不要编造。';
const TRANSCRIBE_PROMPT: string = '请逐字转写这段语音，只输出转写内容，不要回答，也不要补充说明。';
const VOICE_ANSWER_PROMPT: string = '结合画面，回答用户刚才的语音提问。';

const N_CTX: number = 4096;
const N_THREADS: number = 6;
const IMAGE_MAX_TOKENS: number = 140;
const MAX_VIDEO_FRAMES: number = 8;

// GPU 后端：只有当 HAP 用 GEMMA_VULKAN=ON 构建、且设备 Vulkan 驱动可用时才会生效。
// 加载失败会自动回退到 CPU。
const USE_GPU: boolean = false;

const TEXT_PROMPTS: string[] = ['介绍一下你自己', '用三句话解释什么是端侧大模型', '写一首关于海的短诗'];
const AUDIO_PROMPTS: string[] = ['这段音频说了什么？', '总结一下这段音频', '音频里是什么声音？'];
const IMAGE_PROMPTS: string[] = ['描述这张图片', '图里有哪些文字？', '这是什么？', '它有什么用途？'];
const VIDEO_PROMPTS: string[] = ['描述这个视频', '视频里发生了什么？', '画面里有哪些物体？'];

class Palette {
  static readonly BG: string = '#06080C';
  static readonly SHEET: string = '#0C0F15';
  static readonly SURFACE: string = 'rgba(255,255,255,0.05)';
  static readonly SURFACE_2: string = 'rgba(255,255,255,0.09)';
  static readonly HAIRLINE: string = 'rgba(255,255,255,0.08)';
  static readonly TEXT: string = '#F5F7FA';
  static readonly TEXT_2: string = '#A6B0BF';
  static readonly TEXT_3: string = '#5C6779';
  static readonly GLASS: string = 'rgba(10,13,19,0.55)';
  static readonly MIC_BODY: string = 'rgba(16,20,28,0.72)';
  static readonly ACCENT: string = '#7B9BFF';
  static readonly OBSERVE: string = '#3DDC97';
  static readonly LISTEN: string = '#5B9DFF';
  static readonly THINK: string = '#B49CFF';
  static readonly SPEAK: string = '#4CC9F0';
  static readonly LOAD: string = '#FFC94D';
  static readonly ERROR: string = '#FF6B6B';
}

function modeIcon(mode: Mode): string {
  switch (mode) {
    case Mode.LIVE:
      return 'eye';
    case Mode.TEXT:
      return 'text';
    case Mode.AUDIO:
      return 'wave';
    case Mode.IMAGE:
      return 'image';
    case Mode.VIDEO:
      return 'film';
    default:
      return 'chat';
  }
}

function phaseColor(phase: Phase): string {
  switch (phase) {
    case Phase.LOADING:
      return Palette.LOAD;
    case Phase.LISTENING:
      return Palette.LISTEN;
    case Phase.THINKING:
      return Palette.THINK;
    case Phase.SPEAKING:
      return Palette.SPEAK;
    case Phase.ERROR:
      return Palette.ERROR;
    default:
      return Palette.OBSERVE;
  }
}

function formatStats(stats: TurnStats | undefined): string {
  if (stats === undefined) {
    return '';
  }
  const lines: string[] = [];
  // 预填充：速率 + 耗时 + token 数（promptTokens 为本轮新增提示词，不含已缓存历史）
  const prefillTps = stats.promptTokens * 1000 / Math.max(1, stats.prefillMs);
  lines.push(`预填充 ${prefillTps.toFixed(0)} tok/s · ${(stats.prefillMs / 1000).toFixed(2)}s · ${stats.promptTokens} tok`);
  // 首字延迟：从发起到第一个生成 token
  lines.push(`首字 ${(stats.firstTokenMs / 1000).toFixed(2)}s`);
  // 解码：速率 + 耗时 + token 数
  if (stats.generatedTokens > 0) {
    const decodeTps = stats.generatedTokens * 1000 / Math.max(1, stats.decodeMs);
    lines.push(`解码 ${decodeTps.toFixed(1)} tok/s · ${(stats.decodeMs / 1000).toFixed(1)}s · ${stats.generatedTokens} tok`);
  }
  const extra: string[] = [];
  if (stats.mediaTokens > 0) {
    extra.push(`媒体 ${stats.mediaTokens} tok`);
  }
  if (stats.turnsDropped > 0) {
    extra.push(`丢弃 ${stats.turnsDropped} 轮旧对话`);
  }
  if (stats.cancelled) {
    extra.push('已打断');
  }
  if (extra.length > 0) {
    lines.push(extra.join(' · '));
  }
  return lines.join('\n');
}

// 语音播报前去掉 Markdown 记号
function stripMarkup(text: string): string {
  let out = '';
  for (let i = 0; i < text.length; i++) {
    const c = text.charAt(i);
    if (c !== '*' && c !== '#' && c !== '`' && c !== '_') {
      out += c;
    }
  }
  return out;
}

@Entry
@Component
struct Index {
  // 模型
  @State phase: Phase = Phase.LOADING;
  @State statusText: string = '正在准备 AI 模型';
  @State loadProgress: number = 0;
  @State loadStage: string = '';
  @State modelLine: string = '';
  @State modelMissing: boolean = false;
  @State missingFiles: string = '';
  @State errorText: string = '';
  // 交互
  @State mode: Mode = Mode.LIVE;
  @State inputText: string = '';
  @State showKeyboard: boolean = false;
  @State muted: boolean = false;
  @State thinkingMode: boolean = false;
  @State transcriptOn: boolean = true;
  @State ttsReady: boolean = false;
  @State busy: boolean = false;
  // 对话
  @State messages: ChatMessage[] = [];
  @State liveQuestion: string = '';
  @State liveAnswer: string = '';
  @State liveThinking: string = '';
  @State lastStats: string = '';
  // 摄像头 / 麦克风
  @State cameraReady: boolean = false;
  @State cameraError: string = '';
  @State previewW: number = 360;
  @State previewH: number = 640;
  @State recording: boolean = false;
  @State audioLevel: number = 0;
  @State waveBars: number[] = new Array<number>(28).fill(0);
  // 音频
  @State audioPath: string = '';
  @State audioName: string = '';
  @State audioDurationMs: number = 0;
  @State audioPlaying: boolean = false;
  // 图片 / 视频
  @State imagePath: string = '';
  @State videoPath: string = '';
  @State videoDurationMs: number = 0;
  @State frames: VideoFrame[] = [];
  @State videoPlaying: boolean = false;
  @State extracting: boolean = false;
  // 面板
  @State showHistory: boolean = false;
  @State showSettings: boolean = false;
  // 模型下载
  @State downloading: boolean = false;
  @State downloadStage: string = 'download';
  @State downloadFile: string = '';
  @State downloadReceived: number = 0;
  @State downloadSpeed: number = 0;
  @State downloadError: string = '';
  @State showCustomUrl: boolean = false;
  @State customUrl: string = 'http://127.0.0.1:18765';
  // 沉浸式安全区（px，由 EntryAbility 写入）
  @StorageProp('topInsetPx') topInsetPx: number = 0;
  @StorageProp('bottomInsetPx') bottomInsetPx: number = 0;

  private camera: CameraService = new CameraService();
  private recorder: AudioRecorder = new AudioRecorder();
  private speech: SpeechService = new SpeechService();
  private downloader: ModelDownloader = new ModelDownloader();
  private player: MediaPlayer = new MediaPlayer();
  private previewController: XComponentController = new XComponentController();
  private videoController: XComponentController = new XComponentController();
  private previewSurfaceId: string = '';
  private videoSurfaceId: string = '';
  private context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private listScroller: Scroller = new Scroller();
  private msgSeq: number = 0;
  private ttsBuffer: string = '';
  private recordPath: string = '';
  private pendingQuestion: string = '';
  private pendingTag: string = '';
  private pendingThumb: string = '';
  private cameraGranted: boolean = false;
  private micGranted: boolean = false;
  private loadingModel: boolean = false;
  private startingCamera: boolean = false;

  aboutToAppear(): void {
    // 先用整屏尺寸铺满预览，onAreaChange 之后还会再校正
    try {
      const screen = display.getDefaultDisplaySync();
      this.layoutPreview(px2vp(screen.width), px2vp(screen.height));
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'display query failed');
    }
    this.player.onPlayingChange = (playing: boolean): void => {
      this.audioPlaying = playing;
      this.videoPlaying = playing;
    };
    // prepare 后播放器上报真实时长（导入的音频事先不知道时长）
    this.player.onDuration = (ms: number): void => {
      if (this.mode === Mode.AUDIO && ms > 0) {
        this.audioDurationMs = ms;
      }
    };
    this.speech.setOnIdle((): void => {
      this.settle();
    });
    this.init();
  }

  aboutToDisappear(): void {
    this.downloader.cancel();
    GemmaEngine.cancel();
    this.speech.release();
    this.recorder.stop();
    this.camera.stop();
    this.player.release();
  }

  // ---------- 初始化 ----------

  private async init(): Promise<void> {
    await this.requestPermissions();
    this.ttsReady = await this.speech.init();
    await this.loadModel();
    if (this.mode === Mode.LIVE) {
      await this.startCamera();
    }
  }

  private async requestPermissions(): Promise<void> {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const permissions: Permissions[] =
        ['ohos.permission.CAMERA', 'ohos.permission.MICROPHONE'];
      const result = await atManager.requestPermissionsFromUser(this.context, permissions);
      for (let i = 0; i < result.permissions.length; i++) {
        const granted = result.authResults[i] === 0;
        if (result.permissions[i] === 'ohos.permission.CAMERA') {
          this.cameraGranted = granted;
        } else if (result.permissions[i] === 'ohos.permission.MICROPHONE') {
          this.micGranted = granted;
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'requestPermissions failed: %{public}s', (e as Error).message);
    }
  }

  private async loadModel(): Promise<void> {
    if (this.loadingModel) {
      return;
    }
    this.loadingModel = true;
    const status = ModelFiles.status(this.context);
    const missing: string[] = [];
    if (!status.modelExists) {
      missing.push(MODEL_FILE);
    }
    if (!status.mmprojExists) {
      missing.push(MMPROJ_FILE);
    }
    if (missing.length > 0) {
      this.modelMissing = true;
      this.missingFiles = missing.join('\n');
      this.phase = Phase.ERROR;
      this.statusText = '未找到模型文件';
      this.loadingModel = false;
      return;
    }

    // 换用 QAT 权重后，旧版文件不再使用，顺手删掉释放空间
    const freed = ModelFiles.removeLegacy(this.context);
    if (freed > 0) {
      hilog.info(DOMAIN, TAG, 'removed legacy weights: %{public}s', formatBytes(freed));
    }

    this.modelMissing = false;
    this.errorText = '';
    this.phase = Phase.LOADING;
    this.statusText = '正在准备 AI 模型';
    this.loadProgress = 0;
    this.loadStage = 'model';

    const config: LoadConfig = {
      modelPath: ModelFiles.modelPath(this.context),
      mmprojPath: ModelFiles.mmprojPath(this.context),
      nCtx: N_CTX,
      nThreads: N_THREADS,
      nBatch: 512,
      imageMaxTokens: IMAGE_MAX_TOKENS
    };
    GemmaEngine.setSystemPrompt(SYSTEM_PROMPT);
    try {
      let info: ModelInfo;
      try {
        config.useGpu = USE_GPU;
        info = await GemmaEngine.load(config, (stage: string, value: number): void => {
          this.loadStage = stage;
          this.loadProgress = value;
        });
      } catch (gpuError) {
        // GPU 初始化失败（驱动不支持/无权限）就退回 CPU，不让应用卡在错误页
        this.errorText = `GPU 加载失败，已回退 CPU：${GemmaError.wrap(gpuError as Object).message}`;
        config.useGpu = false;
        info = await GemmaEngine.load(config, (stage: string, value: number): void => {
          this.loadStage = stage;
          this.loadProgress = value;
        });
      }
      const caps: string[] = [];
      if (info.vision) {
        caps.push('视觉');
      }
      if (info.audio) {
        caps.push('音频');
      }
      this.modelLine = `${info.gpu ? 'GPU' : 'CPU'} · ${info.desc} · ${formatBytes(info.sizeBytes)} · ${info.nCtx} ctx` +
        (caps.length > 0 ? ` · ${caps.join(' / ')}` : '');
      this.phase = Phase.READY;
      this.statusText = this.mode === Mode.LIVE ? '正在观察' : '你可以继续提问';
    } catch (e) {
      this.errorText = GemmaError.wrap(e as Object).message;
      this.phase = Phase.ERROR;
      this.statusText = '模型加载失败';
    }
    this.loadingModel = false;
  }

  // ---------- 模型下载 ----------

  private setKeepScreenOn(on: boolean): void {
    window.getLastWindow(this.context).then((win: window.Window) => {
      win.setWindowKeepScreenOn(on);
    }).catch((e: Error) => {
      hilog.warn(DOMAIN, TAG, 'setKeepScreenOn failed: %{public}s', e.message);
    });
  }

  // bases 为空数组表示用每个文件自己的镜像列表（文本在 Google 仓库，投影器在 ggml-org）
  private async startDownload(bases: string[]): Promise<void> {
    if (this.downloading) {
      return;
    }
    this.downloading = true;
    this.downloadError = '';
    this.downloadReceived = 0;
    this.downloadSpeed = 0;
    this.setKeepScreenOn(true);
    try {
      await this.downloader.download(this.context, bases, (status: DownloadStatus): void => {
        this.downloadStage = status.stage;
        this.downloadFile = status.fileName;
        this.downloadReceived = status.received;
        this.downloadSpeed = status.speed;
      });
      this.downloading = false;
      this.setKeepScreenOn(false);
      await this.loadModel();
    } catch (e) {
      this.downloading = false;
      this.setKeepScreenOn(false);
      this.downloadError = (e as Error).message;
    }
  }

  private cancelDownload(): void {
    this.downloader.cancel();
  }

  private downloadProgress(): number {
    return Math.min(1, this.downloadReceived / MODEL_TOTAL_BYTES);
  }

  private downloadLabel(): string {
    const action = this.downloadStage === 'verify' ? '校验' : '下载';
    const speed = this.downloadStage === 'verify' || this.downloadSpeed <= 0 ? '' : ` · ${formatBytes(this.downloadSpeed)}/s`;
    return `${action} ${this.downloadFile} · ${formatBytes(this.downloadReceived)} / ${formatBytes(MODEL_TOTAL_BYTES)}${speed}`;
  }

  // ---------- 摄像头 ----------

  private async startCamera(): Promise<void> {
    if (this.mode !== Mode.LIVE || this.previewSurfaceId.length === 0 || this.startingCamera) {
      return;
    }
    if (!this.cameraGranted) {
      this.cameraError = '没有摄像头权限，请在系统设置里开启';
      return;
    }
    this.startingCamera = true;
    try {
      await this.camera.start(this.context, this.previewSurfaceId);
      this.cameraReady = true;
      this.cameraError = '';
    } catch (e) {
      this.cameraReady = false;
      this.cameraError = (e as Error).message;
    }
    this.startingCamera = false;
  }

  private layoutPreview(w: number, h: number): void {
    if (w <= 0 || h <= 0) {
      return;
    }
    const aspect = 16 / 9; // 竖屏下预览画面高宽比
    if (h / w > aspect) {
      this.previewH = h;
      this.previewW = h / aspect;
    } else {
      this.previewW = w;
      this.previewH = w * aspect;
    }
  }

  private async captureFrame(): Promise<string> {
    if (!this.cameraReady) {
      return '';
    }
    try {
      return await this.camera.captureFrame(ModelFiles.newMediaPath(this.context, 'capture', 'jpg'));
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'captureFrame failed: %{public}s', (e as Error).message);
      return '';
    }
  }

  // ---------- 模式 ----------

  private async switchMode(mode: Mode): Promise<void> {
    if (mode === this.mode) {
      return;
    }
    const leaving = this.mode;
    this.mode = mode;
    if (leaving === Mode.LIVE) {
      if (this.recording) {
        this.recording = false;
        await this.recorder.stop();
        this.audioLevel = 0;
      }
      await this.camera.stop();
      this.cameraReady = false;
    } else if (leaving === Mode.AUDIO || leaving === Mode.VIDEO) {
      await this.player.release();
      this.audioPlaying = false;
      this.videoPlaying = false;
    }
    if (mode === Mode.AUDIO && this.audioPath.length > 0) {
      await this.loadAudioPlayer();
    }
    this.settle();
  }

  // ---------- 一轮对话 ----------

  private settle(): void {
    if (this.phase === Phase.LOADING || this.phase === Phase.ERROR) {
      return;
    }
    if (this.recording) {
      this.phase = Phase.LISTENING;
      this.statusText = '我在听';
    } else if (this.speech.isSpeaking()) {
      this.phase = Phase.SPEAKING;
      this.statusText = '正在回答';
    } else {
      this.phase = Phase.READY;
      this.statusText = this.mode === Mode.LIVE ? '正在观察' : '你可以继续提问';
    }
  }

  private interrupt(): void {
    GemmaEngine.cancel();
    this.speech.stop();
    this.ttsBuffer = '';
    if (!this.recording && (this.phase === Phase.SPEAKING || this.phase === Phase.THINKING)) {
      this.phase = Phase.READY;
      this.statusText = this.mode === Mode.LIVE ? '正在观察' : '你可以继续提问';
    }
  }

  private sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(resolve, ms);
    });
  }

  private async waitIdle(): Promise<void> {
    let waited = 0;
    while (this.busy && waited < 10000) {
      await this.sleep(60);
      waited += 60;
    }
  }

  // target: 'question' 把输出流式写到 liveQuestion（语音转写），'answer' 写到 liveAnswer
  private async runPass(req: TurnRequest, target: string, speak: boolean): Promise<string> {
    await this.waitIdle();
    this.busy = true;
    if (target === 'answer') {
      this.phase = Phase.THINKING;
      this.statusText = this.mode === Mode.LIVE ? '正在理解画面' : '正在思考';
      // 问题立刻上屏，回答随后在下方流式出现，而不是等回答完才一起显示
      const q = this.pendingQuestion.length > 0 ? this.pendingQuestion : '（语音提问）';
      const user = new ChatMessage(++this.msgSeq, 'user', q, this.pendingTag);
      user.mediaPath = this.pendingThumb;
      this.messages = this.messages.concat([user]);
      this.scrollToBottom();
    }

    let text = '';
    let thinking = '';
    let stats: TurnStats | undefined = undefined;
    let error = '';
    let settled = false;
    try {
      stats = await GemmaEngine.generate(req, (piece: string, isThinking: boolean): void => {
        if (settled) {
          return; // 迟到于 Promise 的 token 回调
        }
        if (isThinking) {
          thinking += piece;
          if (target === 'answer') {
            this.liveThinking = thinking;
          }
          return;
        }
        text += piece;
        if (target === 'question') {
          this.liveQuestion = text;
        } else {
          this.liveAnswer = text;
          if (speak) {
            this.feedTts(piece);
          }
        }
      });
    } catch (e) {
      const err = GemmaError.wrap(e as Object);
      if (err.code !== 'CANCELLED') {
        error = err.message;
      }
    }
    settled = true;
    this.busy = false;
    if (stats !== undefined) {
      // token 回调可能还没投递完，最终文本以引擎返回的为准
      text = stats.answer;
      thinking = stats.thinking;
      if (target === 'question') {
        this.liveQuestion = text;
      } else {
        this.liveAnswer = text;
        this.liveThinking = thinking;
      }
    }

    if (target === 'answer') {
      this.flushTts();
      // 问题已在开头加入，这里只补上回答
      const bot = new ChatMessage(++this.msgSeq, 'assistant', text, '');
      bot.thinking = thinking;
      bot.stats = formatStats(stats);
      bot.failed = error.length > 0;
      if (error.length > 0 && text.length === 0) {
        bot.text = error;
      }
      this.messages = this.messages.concat([bot]);
      this.lastStats = bot.stats;
      this.scrollToBottom();
      this.settle();
    }
    return text;
  }

  private async runTurn(req: TurnRequest, question: string, tag: string, thumb: string): Promise<void> {
    this.pendingQuestion = question;
    this.pendingTag = tag;
    this.pendingThumb = thumb;
    this.liveQuestion = question;
    this.liveAnswer = '';
    this.liveThinking = '';
    this.lastStats = '';
    await this.runPass(req, 'answer', true);
  }

  // 文本提问：按当前模式附带画面 / 图片 / 音频 / 视频帧
  private async onSend(): Promise<void> {
    const text = this.inputText.trim();
    if (text.length === 0 || this.phase === Phase.LOADING || this.phase === Phase.ERROR || this.recording) {
      return;
    }
    this.inputText = '';
    this.speech.stop();
    await this.ask(text);
  }

  private async ask(text: string): Promise<void> {
    const req: TurnRequest = { text: text, nPredict: 512, thinking: this.thinkingMode };
    let tag = '文本';
    let thumb = '';
    if (this.mode === Mode.LIVE) {
      const frame = await this.captureFrame();
      if (frame.length > 0) {
        const media: MediaInput = { path: frame };
        req.images = [media];
        tag = '画面';
        thumb = frame;
      }
    } else if (this.mode === Mode.IMAGE && this.imagePath.length > 0) {
      const media: MediaInput = { path: this.imagePath };
      req.images = [media];
      tag = '图片';
      thumb = this.imagePath;
    } else if (this.mode === Mode.AUDIO && this.audioPath.length > 0) {
      req.audios = [this.audioPath];
      tag = '音频';
    } else if (this.mode === Mode.VIDEO && this.frames.length > 0) {
      req.images = this.frames.map((f: VideoFrame): MediaInput => {
        const media: MediaInput = { path: f.path, timestampMs: f.timestampMs };
        return media;
      });
      req.video = true;
      tag = `视频 · ${this.frames.length} 帧`;
      thumb = this.frames[0].path;
    }
    await this.runTurn(req, text, tag, thumb);
  }

  // ---------- 语音 ----------

  private async onMicTap(): Promise<void> {
    if (this.phase === Phase.LOADING || this.phase === Phase.ERROR) {
      return;
    }
    if (this.recording) {
      await this.finishRecording();
      return;
    }
    this.interrupt();
    await this.waitIdle();
    if (!this.micGranted) {
      this.toast('没有麦克风权限，请在系统设置里开启');
      return;
    }
    const path = ModelFiles.newMediaPath(this.context, 'voice', 'wav');
    const callbacks: RecorderCallbacks = {
      onLevel: (level: number): void => {
        this.audioLevel = level;
        const bars = this.waveBars.slice(1);
        bars.push(level);
        this.waveBars = bars;
      },
      onSilence: (): void => {
        this.finishRecording();
      }
    };
    try {
      await this.recorder.start(path, callbacks);
      this.recordPath = path;
      this.recording = true;
      this.liveQuestion = '';
      this.liveAnswer = '';
      this.liveThinking = '';
      this.lastStats = '';
      this.phase = Phase.LISTENING;
      this.statusText = '我在听';
    } catch (e) {
      this.toast(`无法获取麦克风输入：${(e as Error).message}`);
    }
  }

  private async finishRecording(): Promise<void> {
    if (!this.recording) {
      return;
    }
    this.recording = false;
    const duration = this.recorder.durationMs();
    await this.recorder.stop();
    this.audioLevel = 0;
    const path = this.recordPath;
    this.recordPath = '';

    if (duration < 500 || path.length === 0) {
      this.settle();
      this.toast('说话时间太短');
      return;
    }
    if (this.mode === Mode.AUDIO) {
      await this.useAudio(path, duration, '录音');
      return;
    }

    const frame = await this.captureFrame();
    this.pendingQuestion = '';
    this.pendingTag = frame.length > 0 ? '语音 · 画面' : '语音';
    this.pendingThumb = frame;
    this.liveQuestion = '';
    this.liveAnswer = '';
    this.liveThinking = '';

    if (this.transcriptOn) {
      const transcribe: TurnRequest = {
        text: TRANSCRIBE_PROMPT,
        audios: [path],
        nPredict: 160,
        thinking: false
      };
      const heard = await this.runPass(transcribe, 'question', false);
      if (heard.trim().length > 0) {
        this.pendingQuestion = heard.trim();
      }
    }

    const answer: TurnRequest = {
      text: VOICE_ANSWER_PROMPT,
      audios: [path],
      nPredict: 512,
      thinking: this.thinkingMode
    };
    if (frame.length > 0) {
      const media: MediaInput = { path: frame };
      answer.images = [media];
    }
    this.liveAnswer = '';
    this.liveThinking = '';
    await this.runPass(answer, 'answer', true);
  }

  private feedTts(piece: string): void {
    this.ttsBuffer += piece;
    let cut = -1;
    for (let i = 0; i < this.ttsBuffer.length; i++) {
      const c = this.ttsBuffer.charAt(i);
      if (c === '。' || c === '！' || c === '？' || c === '!' || c === '?' || c === '\n' || c === '；') {
        cut = i;
        break;
      }
    }
    if (cut >= 0 && this.ttsBuffer.length >= 12) {
      const sentence = this.ttsBuffer.substring(0, cut + 1);
      this.ttsBuffer = this.ttsBuffer.substring(cut + 1);
      this.speech.speak(stripMarkup(sentence));
      if (!this.recording && this.phase !== Phase.SPEAKING) {
        this.phase = Phase.SPEAKING;
        this.statusText = '正在回答';
      }
    }
  }

  private flushTts(): void {
    if (this.ttsBuffer.trim().length > 0) {
      this.speech.speak(stripMarkup(this.ttsBuffer));
    }
    this.ttsBuffer = '';
  }

  private toggleMute(): void {
    this.muted = !this.muted;
    this.speech.setMuted(this.muted);
    this.settle();
  }

  // ---------- 音频 ----------

  private async useAudio(path: string, durationMs: number, name: string): Promise<void> {
    this.audioPath = path;
    this.audioName = name;
    this.audioDurationMs = durationMs;
    await this.loadAudioPlayer();
    const req: TurnRequest = {
      text: '请转写这段音频，并简要说明它的内容。',
      audios: [path],
      nPredict: 512,
      thinking: this.thinkingMode
    };
    await this.runTurn(req, '请转写这段音频，并简要说明它的内容。', '音频', '');
  }

  private async loadAudioPlayer(): Promise<void> {
    if (this.mode !== Mode.AUDIO || this.audioPath.length === 0) {
      return;
    }
    try {
      this.player.setLoop(false);
      await this.player.load(this.audioPath, '');
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'audio player load failed: %{public}s', (e as Error).message);
    }
  }

  private async toggleAudio(): Promise<void> {
    if (this.audioPath.length === 0) {
      return;
    }
    if (this.audioPlaying) {
      await this.player.pause();
    } else {
      // 导入后若播放器未就绪（或加载的是别的文件），先重载再播，避免点了没反应
      if (!this.player.isPrepared() || this.player.getLoadedPath() !== this.audioPath) {
        await this.loadAudioPlayer();
      }
      await this.player.play();
    }
  }

  private async pickAudio(): Promise<void> {
    if (this.busy) {
      return;
    }
    try {
      const picked: PickedAudio = await MediaService.pickAudio(this.context);
      if (picked.path.length === 0) {
        return;
      }
      this.speech.stop();
      await this.useAudio(picked.path, 0, picked.name);
    } catch (e) {
      this.toast(`选择音频失败：${(e as Error).message}`);
    }
  }

  // ---------- 图片 ----------

  private async chooseImage(takePhoto: boolean): Promise<void> {
    if (this.busy) {
      return;
    }
    try {
      const path = takePhoto ? await MediaService.takePhoto(this.context) : await MediaService.pickImage(this.context);
      if (path.length === 0) {
        return;
      }
      this.imagePath = path;
      this.speech.stop();
      await this.ask('请描述这张图片。');
    } catch (e) {
      this.toast(`获取图片失败：${(e as Error).message}`);
    }
  }

  // 实时页的图片按钮：选一张图直接提问，不打断摄像头
  private async pickImageForLive(): Promise<void> {
    if (this.busy || this.recording) {
      return;
    }
    try {
      const path = await MediaService.pickImage(this.context);
      if (path.length === 0) {
        return;
      }
      this.imagePath = path;
      this.speech.stop();
      const question = '请描述这张图片。';
      const media: MediaInput = { path: path };
      const req: TurnRequest = {
        text: question,
        images: [media],
        nPredict: 512,
        thinking: this.thinkingMode
      };
      await this.runTurn(req, question, '图片', path);
    } catch (e) {
      this.toast(`选择图片失败：${(e as Error).message}`);
    }
  }

  // ---------- 视频 ----------

  private async pickVideo(): Promise<void> {
    if (this.busy || this.extracting) {
      return;
    }
    try {
      const path = await MediaService.pickVideo(this.context);
      if (path.length === 0) {
        return;
      }
      this.speech.stop();
      await this.player.release();
      this.videoPlaying = false;
      this.extracting = true;
      this.videoPath = path;
      this.frames = [];
      const info = await MediaService.videoInfo(path);
      this.videoDurationMs = info.durationMs;
      const count = Math.max(2, Math.min(MAX_VIDEO_FRAMES, Math.round(info.durationMs / 1000)));
      this.frames = await MediaService.extractFrames(this.context, path, info, count);
      this.extracting = false;
      await this.loadVideoPlayer();
      const question = '请描述这个视频里发生了什么。';
      const req: TurnRequest = {
        text: question,
        images: this.frames.map((f: VideoFrame): MediaInput => {
          const media: MediaInput = { path: f.path, timestampMs: f.timestampMs };
          return media;
        }),
        video: true,
        nPredict: 512,
        thinking: this.thinkingMode
      };
      const thumb = this.frames.length > 0 ? this.frames[0].path : '';
      await this.runTurn(req, question, `视频 · ${this.frames.length} 帧`, thumb);
    } catch (e) {
      this.extracting = false;
      this.toast(`处理视频失败：${(e as Error).message}`);
    }
  }

  private async loadVideoPlayer(): Promise<void> {
    if (this.mode !== Mode.VIDEO || this.videoPath.length === 0 || this.videoSurfaceId.length === 0) {
      return;
    }
    try {
      this.player.setLoop(true);
      await this.player.load(this.videoPath, this.videoSurfaceId);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'video player load failed: %{public}s', (e as Error).message);
    }
  }

  private async toggleVideo(): Promise<void> {
    if (this.videoPath.length === 0) {
      return;
    }
    if (this.videoPlaying) {
      await this.player.pause();
    } else {
      await this.player.play();
    }
  }

  // ---------- 其他 ----------

  private async clearChat(): Promise<void> {
    this.interrupt();
    await this.waitIdle();
    try {
      await GemmaEngine.reset();
    } catch (e) {
      this.toast(GemmaError.wrap(e as Object).message);
    }
    this.messages = [];
    this.liveQuestion = '';
    this.liveAnswer = '';
    this.liveThinking = '';
    this.lastStats = '';
  }

  private scrollToBottom(): void {
    setTimeout((): void => {
      this.listScroller.scrollEdge(Edge.Bottom);
    }, 60);
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2200 });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'toast failed');
    }
  }

  private hintText(): string {
    switch (this.phase) {
      case Phase.LISTENING:
        return '我在听…请说出你想了解的问题';
      case Phase.THINKING:
        return this.mode === Mode.LIVE ? '正在理解画面…' : '正在思考…';
      case Phase.SPEAKING:
        return '正在回答…';
      default:
        return '你可以直接问我关于眼前事物的问题';
    }
  }

  private stageLabel(): string {
    switch (this.loadStage) {
      case 'model':
        return '加载语言模型';
      case 'mmproj':
        return '加载视觉与音频编码器';
      case 'ready':
        return '就绪';
      default:
        return '准备中';
    }
  }

  private inputPlaceholder(): string {
    switch (this.mode) {
      case Mode.LIVE:
        return '关于眼前画面提问…';
      case Mode.AUDIO:
        return this.audioPath.length > 0 ? '关于这段音频提问…' : '先录音或选择音频';
      case Mode.IMAGE:
        return this.imagePath.length > 0 ? '关于这张图片提问…' : '先拍照或选择图片';
      case Mode.VIDEO:
        return this.frames.length > 0 ? '关于这个视频提问…' : '先选择视频';
      default:
        return '输入消息…';
    }
  }

  // ================= 界面 =================

  build() {
    Stack() {
      if (this.mode === Mode.LIVE) {
        this.LiveStage()
      } else {
        this.PageStage()
      }

      if (this.phase === Phase.LOADING || this.phase === Phase.ERROR) {
        this.ModelOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Palette.BG)
    .ignoreLayoutSafeArea()
    .bindSheet($$this.showHistory, this.HistorySheet(), {
      height: SheetSize.LARGE,
      backgroundColor: Palette.SHEET,
      showClose: true
    })
    .bindSheet($$this.showSettings, this.SettingsSheet(), {
      height: SheetSize.MEDIUM,
      backgroundColor: Palette.SHEET,
      showClose: true
    })
  }

  @Builder
  Header() {
    Row() {
      Stack() {
        AppIcon({ iconName: 'sparkle', iconSize: 17, color: '#FFFFFF' })
      }
      .width(32)
      .height(32)
      .borderRadius(10)
      .linearGradient({ angle: 135, colors: [['#5B7CFF', 0.0], ['#8B5CF6', 1.0]] })

      Column() {
        Text('Gemma 4 E2B')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(Palette.TEXT)
          .letterSpacing(0.2)
        Text(this.modelLine.length > 0 ? this.modelLine : '端侧多模态助手')
          .fontSize(10)
          .fontColor(Palette.TEXT_3)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 1 })
      }
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 10 })
      .layoutWeight(1)

      this.StatusPill()
      this.IconButton('gear', (): void => {
        this.showSettings = true;
      })
    }
    .width('100%')
  }

  @Builder
  StatusPill() {
    Row() {
      if (this.phase === Phase.LOADING) {
        LoadingProgress()
          .width(13)
          .height(13)
          .color(phaseColor(this.phase))
      } else {
        Circle()
          .width(7)
          .height(7)
          .fill(phaseColor(this.phase))
      }
      Text(this.statusText)
        .fontSize(12)
        .fontColor(Palette.TEXT)
        .margin({ left: 6 })
    }
    .padding({ left: 10, right: 12, top: 6, bottom: 6 })
    .backgroundColor(Palette.GLASS)
    .backdropBlur(24)
    .borderRadius(15)
    .border({ width: 1, color: Palette.HAIRLINE })
    .margin({ right: 8 })
  }

  @Builder
  IconButton(name: string, action: () => void) {
    Stack() {
      AppIcon({ iconName: name, iconSize: 20, color: Palette.TEXT })
    }
    .width(44)
    .height(44)
    .borderRadius(22)
    .backgroundColor(Palette.GLASS)
    .backdropBlur(24)
    .border({ width: 1, color: Palette.HAIRLINE })
    .margin({ left: 8 })
    .onClick(() => {
      action();
    })
  }

  @Builder
  MuteButton() {
    Stack() {
      AppIcon({
        iconName: this.muted ? 'mute' : 'speaker',
        iconSize: 20,
        color: this.muted ? Palette.TEXT_3 : Palette.TEXT
      })
    }
    .width(44)
    .height(44)
    .borderRadius(22)
    .backgroundColor(Palette.GLASS)
    .backdropBlur(24)
    .border({ width: 1, color: Palette.HAIRLINE })
    .margin({ left: 8 })
    .onClick(() => {
      this.toggleMute();
    })
  }

  @Builder
  ModeBar() {
    Row() {
      ForEach([Mode.LIVE, Mode.TEXT, Mode.AUDIO, Mode.IMAGE, Mode.VIDEO], (m: Mode) => {
        Column() {
          AppIcon({
            iconName: modeIcon(m),
            iconSize: 17,
            color: m === this.mode ? '#FFFFFF' : Palette.TEXT_2
          })
          Text(modeLabel(m))
            .fontSize(11)
            .fontColor(m === this.mode ? '#FFFFFF' : Palette.TEXT_2)
            .fontWeight(m === this.mode ? FontWeight.Medium : FontWeight.Normal)
            .margin({ top: 3 })
        }
        .width(60)
        .height(50)
        .borderRadius(15)
        .justifyContent(FlexAlign.Center)
        .linearGradient(m === this.mode ?
          { angle: 135, colors: [['#5B7CFF', 0.0], ['#8B5CF6', 1.0]] } :
          { angle: 0, colors: [[Color.Transparent, 0.0], [Color.Transparent, 1.0]] })
        .onClick(() => {
          this.switchMode(m);
        })
      }, (m: Mode) => `${m}`)
    }
    .padding(5)
    .backgroundColor(Palette.GLASS)
    .backdropBlur(28)
    .borderRadius(20)
    .border({ width: 1, color: Palette.HAIRLINE })
  }

  // ---------- 实时页 ----------

  @Builder
  LiveStage() {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({ id: 'preview', type: XComponentType.SURFACE, controller: this.previewController })
        .width(this.previewW)
        .height(this.previewH)
        .onLoad(() => {
          this.previewSurfaceId = this.previewController.getXComponentSurfaceId();
          this.startCamera();
        })
        .onDestroy(() => {
          this.camera.stop();
          this.cameraReady = false;
        })

      if (this.cameraError.length > 0) {
        Column() {
          AppIcon({ iconName: 'camera', iconSize: 40, color: Palette.TEXT_3 })
          Text('摄像头无法启动')
            .fontSize(18)
            .fontColor(Palette.TEXT)
            .margin({ top: 12 })
          Text(this.cameraError)
            .fontSize(13)
            .fontColor(Palette.TEXT_2)
            .margin({ top: 6 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(Palette.BG)
      }

      // 上下压暗，保证叠在画面上的文字可读
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 180,
          colors: [
            ['rgba(6,8,12,0.85)', 0.0],
            ['rgba(6,8,12,0.0)', 0.28],
            ['rgba(6,8,12,0.0)', 0.52],
            ['rgba(6,8,12,0.94)', 1.0]
          ]
        })

      Column() {
        this.Header()

        Blank()

        this.SubtitleCard()
        if (this.showKeyboard) {
          this.InputBar()
        }
        this.MicRow()
        this.ModeBar()
      }
      .width('100%')
      .height('100%')
      .padding({
        left: 16,
        right: 16,
        top: px2vp(this.topInsetPx) + 10,
        bottom: px2vp(this.bottomInsetPx) + 12
      })
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.layoutPreview(Number(newValue.width), Number(newValue.height));
    })
  }

  @Builder
  SubtitleCard() {
    Column() {
      if (this.liveQuestion.length > 0) {
        Row() {
          AppIcon({ iconName: 'chat', iconSize: 13, color: Palette.TEXT_3 })
          Text(this.liveQuestion)
            .fontSize(13)
            .fontColor(Palette.TEXT_2)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .margin({ left: 6 })
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
      }
      if (this.liveThinking.length > 0 && this.liveAnswer.length === 0) {
        Row() {
          LoadingProgress()
            .width(13)
            .height(13)
            .color(Palette.THINK)
          Text('正在深度思考…')
            .fontSize(13)
            .fontColor(Palette.TEXT_2)
            .margin({ left: 6 })
        }
        .width('100%')
        .margin({ top: 6 })
      }
      if (this.liveAnswer.length > 0) {
        Text(this.liveAnswer)
          .fontSize(18)
          .fontColor(Palette.TEXT)
          .lineHeight(27)
          .maxLines(8)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 6 })
      }
      if (this.liveQuestion.length === 0 && this.liveThinking.length === 0 && this.liveAnswer.length === 0) {
        Text(this.hintText())
          .fontSize(15)
          .fontColor(this.recording ? Palette.TEXT : Palette.TEXT_2)
          .width('100%')
        if (!this.recording && this.phase === Phase.READY) {
          Text('点按麦克风，直接开口提问')
            .fontSize(11)
            .fontColor(Palette.TEXT_3)
            .width('100%')
            .margin({ top: 4 })
        }
      }
      if (this.lastStats.length > 0) {
        Text(this.lastStats)
          .fontSize(10)
          .fontColor(Palette.TEXT_3)
          .width('100%')
          .margin({ top: 8 })
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(Palette.GLASS)
    .backdropBlur(28)
    .borderRadius(22)
    .border({ width: 1, color: Palette.HAIRLINE })
    .margin({ bottom: 14 })
    .onClick(() => {
      this.showHistory = true;
    })
  }

  @Builder
  MicRow() {
    Row() {
      this.IconButton('image', (): void => {
        this.pickImageForLive();
      })
      this.MuteButton()

      Blank()

      Stack() {
        Circle()
          .width(110)
          .height(110)
          .fill(phaseColor(this.phase))
          .opacity(this.recording ? 0.08 + this.audioLevel * 0.2 : 0)
        Circle()
          .width(88)
          .height(88)
          .fill(Color.Transparent)
          .stroke(phaseColor(this.phase))
          .strokeWidth(1.5)
          .opacity(this.recording ? 0.9 : 0.45)
        Stack() {
          Circle()
            .width(74)
            .height(74)
            .fill(this.recording ? Palette.LISTEN : Palette.MIC_BODY)
          AppIcon({
            iconName: this.recording ? 'stop' : 'mic',
            iconSize: 30,
            color: '#FFFFFF'
          })
        }
        .width(74)
        .height(74)
      }
      .width(110)
      .height(110)
      .scale(this.recording ?
        { x: 1 + this.audioLevel * 0.08, y: 1 + this.audioLevel * 0.08 } : { x: 1, y: 1 })
      .animation({ duration: 120, curve: Curve.EaseOut })
      .onClick(() => {
        this.onMicTap();
      })

      Blank()

      this.IconButton('keyboard', (): void => {
        this.showKeyboard = !this.showKeyboard;
      })
      this.IconButton('history', (): void => {
        this.showHistory = true;
      })
    }
    .width('100%')
    .margin({ bottom: 14 })
  }

  // ---------- 能力页 ----------

  @Builder
  PageStage() {
    Column() {
      this.Header()

      if (this.mode === Mode.AUDIO) {
        this.AudioPanel()
      } else if (this.mode === Mode.IMAGE) {
        this.ImagePanel()
      } else if (this.mode === Mode.VIDEO) {
        this.VideoPanel()
      } else if (this.messages.length === 0) {
        this.TextIntro()
      }

      this.ChatList()
      this.InputBar()
      this.ModeBar()
    }
    .width('100%')
    .height('100%')
    .padding({
      left: 16,
      right: 16,
      top: px2vp(this.topInsetPx) + 10,
      bottom: px2vp(this.bottomInsetPx) + 12
    })
  }

  @Builder
  Chips(prompts: string[]) {
    Scroll() {
      Row() {
        ForEach(prompts, (p: string) => {
          Text(p)
            .fontSize(13)
            .fontColor(Palette.TEXT_2)
            .padding({ left: 14, right: 14, top: 8, bottom: 8 })
            .backgroundColor(Palette.SURFACE)
            .borderRadius(17)
            .border({ width: 1, color: Palette.HAIRLINE })
            .margin({ right: 8 })
            .onClick(() => {
              this.speech.stop();
              this.ask(p);
            })
        }, (p: string) => p)
      }
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .margin({ top: 12 })
  }

  @Builder
  PanelButton(label: string, primary: boolean, action: () => void) {
    Row() {
      Text(label)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(primary ? '#FFFFFF' : Palette.TEXT)
    }
    .height(38)
    .padding({ left: 18, right: 18 })
    .borderRadius(19)
    .linearGradient(primary ?
      { angle: 135, colors: [['#5B7CFF', 0.0], ['#8B5CF6', 1.0]] } :
      { angle: 0, colors: [[Color.Transparent, 0.0], [Color.Transparent, 1.0]] })
    .backgroundColor(primary ? Color.Transparent : Palette.SURFACE_2)
    .border({ width: primary ? 0 : 1, color: Palette.HAIRLINE })
    .margin({ right: 8 })
    .onClick(() => {
      action();
    })
  }

  @Builder
  RecordButton() {
    Row() {
      AppIcon({ iconName: this.recording ? 'stop' : 'mic', iconSize: 16, color: '#FFFFFF' })
      Text(this.recording ? '停止录音' : '开始录音')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
        .margin({ left: 6 })
    }
    .height(38)
    .padding({ left: 18, right: 18 })
    .borderRadius(19)
    .linearGradient(this.recording ?
      { angle: 135, colors: [['#FF6B6B', 0.0], ['#FF8E53', 1.0]] } :
      { angle: 135, colors: [['#5B7CFF', 0.0], ['#8B5CF6', 1.0]] })
    .margin({ right: 8 })
    .onClick(() => {
      this.onMicTap();
    })
  }

  @Builder
  PlayAudioButton() {
    Row() {
      AppIcon({ iconName: this.audioPlaying ? 'pause' : 'play', iconSize: 15, color: Palette.TEXT })
      Text(this.audioPlaying ? '停止播放' : '播放')
        .fontSize(14)
        .fontColor(Palette.TEXT)
        .margin({ left: 6 })
    }
    .height(38)
    .padding({ left: 16, right: 16 })
    .borderRadius(19)
    .backgroundColor(Palette.SURFACE_2)
    .border({ width: 1, color: Palette.HAIRLINE })
    .onClick(() => {
      this.toggleAudio();
    })
  }

  @Builder
  TextIntro() {
    Column() {
      Text('纯文本对话')
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
        .fontColor(Palette.TEXT)
        .width('100%')
      Text('Gemma 4 E2B 在本机推理，多轮上下文自动保留。可以在设置里打开思考模式。')
        .fontSize(14)
        .fontColor(Palette.TEXT_2)
        .lineHeight(21)
        .width('100%')
        .margin({ top: 8 })
      this.Chips(TEXT_PROMPTS)
    }
    .width('100%')
    .padding({ top: 20 })
  }

  @Builder
  AudioPanel() {
    Column() {
      Row() {
        ForEach(this.waveBars, (v: number, i: number) => {
          Column()
            .width(4)
            .height(8 + v * 48)
            .borderRadius(2)
            .backgroundColor(this.recording ? Palette.LISTEN : Palette.TEXT_3)
            .margin({ left: 2, right: 2 })
        }, (v: number, i: number) => `${i}:${Math.round(v * 100)}`)
      }
      .height(64)
      .width('100%')
      .justifyContent(FlexAlign.Center)

      Text(this.recording ? '正在录音…说完会自动结束' :
        (this.audioPath.length > 0 ? `${this.audioName} · ${formatDuration(this.audioDurationMs)}` : '录一段话，或选择音频文件'))
        .fontSize(13)
        .fontColor(Palette.TEXT_2)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 6 })

      Row() {
        this.RecordButton()
        this.PanelButton('选择音频', false, (): void => {
          this.pickAudio();
        })
        if (this.audioPath.length > 0) {
          this.PlayAudioButton()
        }
      }
      .margin({ top: 12 })

      if (this.audioPath.length > 0) {
        this.Chips(AUDIO_PROMPTS)
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(Palette.SURFACE)
    .borderRadius(22)
    .border({ width: 1, color: Palette.HAIRLINE })
    .margin({ top: 14 })
  }

  @Builder
  ImagePanel() {
    Column() {
      if (this.imagePath.length > 0) {
        Image('file://' + this.imagePath)
          .width('100%')
          .height(210)
          .objectFit(ImageFit.Contain)
          .borderRadius(16)
          .backgroundColor(Palette.SURFACE_2)
      } else {
        Column() {
          AppIcon({ iconName: 'image', iconSize: 38, color: Palette.TEXT_3 })
          Text('拍一张照片，或从相册选择')
            .fontSize(14)
            .fontColor(Palette.TEXT_2)
            .margin({ top: 10 })
        }
        .width('100%')
        .height(210)
        .justifyContent(FlexAlign.Center)
        .borderRadius(16)
        .backgroundColor(Palette.SURFACE_2)
      }

      Row() {
        this.PanelButton('拍照', true, (): void => {
          this.chooseImage(true);
        })
        this.PanelButton('从相册选择', false, (): void => {
          this.chooseImage(false);
        })
      }
      .margin({ top: 12 })

      if (this.imagePath.length > 0) {
        this.Chips(IMAGE_PROMPTS)
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(Palette.SURFACE)
    .borderRadius(22)
    .border({ width: 1, color: Palette.HAIRLINE })
    .margin({ top: 14 })
  }

  @Builder
  VideoPanel() {
    Column() {
      if (this.videoPath.length > 0) {
        Stack() {
          XComponent({ id: 'video', type: XComponentType.SURFACE, controller: this.videoController })
            .width('100%')
            .height('100%')
            .onLoad(() => {
              this.videoSurfaceId = this.videoController.getXComponentSurfaceId();
              this.loadVideoPlayer();
            })
            .onDestroy(() => {
              this.player.release();
            })
          if (!this.videoPlaying) {
            Stack() {
              AppIcon({ iconName: 'play', iconSize: 26, color: '#FFFFFF' })
            }
            .width(56)
            .height(56)
            .borderRadius(28)
            .backgroundColor(Palette.GLASS)
            .backdropBlur(20)
          }
        }
        .width('100%')
        .aspectRatio(16 / 9)
        .borderRadius(16)
        .clip(true)
        .backgroundColor('#000000')
        .onClick(() => {
          this.toggleVideo();
        })

        if (this.frames.length > 0) {
          Scroll() {
            Row() {
              ForEach(this.frames, (f: VideoFrame) => {
                Column() {
                  Image('file://' + f.path)
                    .width(72)
                    .height(44)
                    .objectFit(ImageFit.Cover)
                    .borderRadius(8)
                  Text(formatDuration(f.timestampMs))
                    .fontSize(10)
                    .fontColor(Palette.TEXT_3)
                    .margin({ top: 3 })
                }
                .margin({ right: 6, top: 10 })
              }, (f: VideoFrame) => f.path)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
        }
      } else {
        Column() {
          AppIcon({ iconName: 'film', iconSize: 38, color: Palette.TEXT_3 })
          Text('选择一个视频，自动抽帧并提问')
            .fontSize(14)
            .fontColor(Palette.TEXT_2)
            .margin({ top: 10 })
        }
        .width('100%')
        .height(160)
        .justifyContent(FlexAlign.Center)
        .borderRadius(16)
        .backgroundColor(Palette.SURFACE_2)
      }

      Row() {
        this.PanelButton('选择视频', true, (): void => {
          this.pickVideo();
        })
        if (this.extracting) {
          LoadingProgress()
            .width(24)
            .height(24)
            .color(Palette.TEXT_2)
        } else if (this.videoPath.length > 0) {
          Text(`${this.frames.length} 帧 · ${formatDuration(this.videoDurationMs)}`)
            .fontSize(13)
            .fontColor(Palette.TEXT_2)
        }
      }
      .margin({ top: 12 })

      if (this.frames.length > 0) {
        this.Chips(VIDEO_PROMPTS)
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(Palette.SURFACE)
    .borderRadius(22)
    .border({ width: 1, color: Palette.HAIRLINE })
    .margin({ top: 14 })
  }

  // ---------- 对话列表 ----------

  @Builder
  ChatList() {
    List({ scroller: this.listScroller }) {
      ForEach(this.messages, (m: ChatMessage) => {
        ListItem() {
          this.MessageBubble(m)
        }
      }, (m: ChatMessage) => m.id.toString())

      if (this.busy) {
        ListItem() {
          this.StreamBubble()
        }
      }
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .margin({ top: 6 })
  }

  @Builder
  MessageBubble(m: ChatMessage) {
    Row() {
      Column() {
        if (m.tag.length > 0) {
          Text(m.tag)
            .fontSize(10)
            .fontColor(m.role === 'user' ? 'rgba(255,255,255,0.75)' : Palette.TEXT_3)
            .margin({ bottom: 4 })
        }
        if (m.mediaPath.length > 0) {
          Image('file://' + m.mediaPath)
            .width(132)
            .height(88)
            .objectFit(ImageFit.Cover)
            .borderRadius(10)
            .margin({ bottom: 6 })
        }
        if (m.role === 'assistant' && m.thinking.length > 0) {
          Row() {
            AppIcon({ iconName: 'sparkle', iconSize: 12, color: Palette.TEXT_3 })
            Text('已深度思考')
              .fontSize(11)
              .fontColor(Palette.TEXT_3)
              .margin({ left: 4 })
          }
          .margin({ bottom: 6 })
        }
        if (m.text.length > 0) {
          Text(m.text)
            .fontSize(16)
            .lineHeight(24)
            .fontColor(m.failed ? Palette.ERROR : (m.role === 'user' ? '#FFFFFF' : Palette.TEXT))
        }
        if (m.stats.length > 0) {
          Text(m.stats)
            .fontSize(10)
            .fontColor(m.role === 'user' ? 'rgba(255,255,255,0.6)' : Palette.TEXT_3)
            .margin({ top: 6 })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .padding(12)
      .linearGradient(m.role === 'user' ?
        { angle: 135, colors: [['#5B7CFF', 0.0], ['#8B5CF6', 1.0]] } :
        { angle: 0, colors: [[Color.Transparent, 0.0], [Color.Transparent, 1.0]] })
      .backgroundColor(m.role === 'user' ? Color.Transparent : Palette.SURFACE)
      .border({ width: m.role === 'user' ? 0 : 1, color: Palette.HAIRLINE })
      .borderRadius(m.role === 'user' ?
        { topLeft: 20, topRight: 20, bottomLeft: 20, bottomRight: 6 } :
        { topLeft: 20, topRight: 20, bottomLeft: 6, bottomRight: 20 })
      .constraintSize({ maxWidth: '86%' })
    }
    .width('100%')
    .justifyContent(m.role === 'user' ? FlexAlign.End : FlexAlign.Start)
    .margin({ top: 8 })
  }

  @Builder
  StreamBubble() {
    Row() {
      Column() {
        if (this.liveAnswer.length > 0) {
          Text(this.liveAnswer)
            .fontSize(16)
            .lineHeight(24)
            .fontColor(Palette.TEXT)
        } else {
          Row() {
            LoadingProgress()
              .width(16)
              .height(16)
              .color(Palette.THINK)
            Text(this.liveThinking.length > 0 ? '正在深度思考…' :
              (this.mode === Mode.LIVE ? '正在理解画面…' : '正在思考…'))
              .fontSize(14)
              .fontColor(Palette.TEXT_2)
              .margin({ left: 8 })
          }
        }
      }
      .alignItems(HorizontalAlign.Start)
      .padding(12)
      .backgroundColor(Palette.SURFACE)
      .border({ width: 1, color: Palette.HAIRLINE })
      .borderRadius({ topLeft: 20, topRight: 20, bottomLeft: 6, bottomRight: 20 })
      .constraintSize({ maxWidth: '86%' })
    }
    .width('100%')
    .justifyContent(FlexAlign.Start)
    .margin({ top: 8 })
  }

  @Builder
  InputBar() {
    Row() {
      TextInput({ text: this.inputText, placeholder: this.inputPlaceholder() })
        .layoutWeight(1)
        .height(48)
        .fontSize(15)
        .fontColor(Palette.TEXT)
        .placeholderColor(Palette.TEXT_3)
        .backgroundColor(Palette.SURFACE_2)
        .borderRadius(24)
        .border({ width: 1, color: Palette.HAIRLINE })
        .padding({ left: 18, right: 18 })
        .onChange((value: string) => {
          this.inputText = value;
        })
        .onSubmit(() => {
          this.onSend();
        })

      Stack() {
        AppIcon({
          iconName: this.busy ? 'stop' : 'send',
          iconSize: 19,
          color: '#FFFFFF'
        })
      }
      .width(48)
      .height(48)
      .borderRadius(24)
      .linearGradient(this.busy ?
        { angle: 135, colors: [['#FF6B6B', 0.0], ['#FF8E53', 1.0]] } :
        { angle: 135, colors: [['#5B7CFF', 0.0], ['#8B5CF6', 1.0]] })
      .margin({ left: 10 })
      .onClick(() => {
        if (this.busy) {
          this.interrupt();
        } else {
          this.onSend();
        }
      })
    }
    .width('100%')
    .margin({ top: 10, bottom: 12 })
  }

  // ---------- 覆盖层与面板 ----------

  @Builder
  ModelOverlay() {
    Column() {
      Stack() {
        AppIcon({ iconName: 'sparkle', iconSize: 38, color: '#FFFFFF' })
      }
      .width(84)
      .height(84)
      .borderRadius(42)
      .linearGradient({ angle: 135, colors: [['#5B7CFF', 0.0], ['#8B5CF6', 1.0]] })
      .margin({ bottom: 24 })

      if (this.modelMissing) {
        Text('还差一步：下载模型')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(Palette.TEXT)
        Text(this.missingFiles)
          .fontSize(12)
          .fontColor(Palette.TEXT_3)
          .margin({ top: 10 })
          .textAlign(TextAlign.Center)
        Text(`权重共 ${formatBytes(MODEL_TOTAL_BYTES)}，下载到本机后才能推理。下载期间请保持应用在前台，中断后可以续传。`)
          .fontSize(13)
          .fontColor(Palette.TEXT_2)
          .lineHeight(20)
          .margin({ top: 10 })
          .textAlign(TextAlign.Center)

        if (this.downloading) {
          Progress({ value: this.downloadProgress() * 100, total: 100, type: ProgressType.Linear })
            .width('100%')
            .color(Palette.ACCENT)
            .margin({ top: 24 })
          Text(this.downloadLabel())
            .fontSize(13)
            .fontColor(Palette.TEXT_2)
            .margin({ top: 10 })
          this.OverlayButton('取消下载', false, (): void => {
            this.cancelDownload();
          })
        } else {
          if (this.downloadError.length > 0) {
            Text(this.downloadError)
              .fontSize(13)
              .fontColor(Palette.ERROR)
              .margin({ top: 12 })
              .textAlign(TextAlign.Center)
          }
          this.OverlayButton('从镜像下载', true, (): void => {
            this.startDownload([]);
          })
          this.OverlayButton(this.showCustomUrl ? '收起电脑传输' : '从电脑传输', false, (): void => {
            this.showCustomUrl = !this.showCustomUrl;
          })
          if (this.showCustomUrl) {
            TextInput({ text: this.customUrl, placeholder: 'http://127.0.0.1:18765' })
              .width('100%')
              .height(44)
              .fontSize(14)
              .fontColor(Palette.TEXT)
              .placeholderColor(Palette.TEXT_3)
              .backgroundColor(Palette.SURFACE_2)
              .borderRadius(14)
              .border({ width: 1, color: Palette.HAIRLINE })
              .margin({ top: 12 })
              .onChange((value: string) => {
                this.customUrl = value;
              })
            Text('电脑端运行 scripts/serve_models.sh，再点下面的按钮。')
              .fontSize(12)
              .fontColor(Palette.TEXT_3)
              .margin({ top: 6 })
            this.OverlayButton('开始传输', true, (): void => {
              this.startDownload([this.customUrl.trim()]);
            })
          }
          Button('重新检查')
            .type(ButtonType.Capsule)
            .height(40)
            .fontSize(14)
            .fontColor(Palette.TEXT_2)
            .backgroundColor(Color.Transparent)
            .margin({ top: 8 })
            .onClick(() => {
              this.loadModel();
            })
        }
      } else if (this.phase === Phase.ERROR) {
        Text('模型加载失败')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(Palette.TEXT)
        Text(this.errorText)
          .fontSize(14)
          .fontColor(Palette.ERROR)
          .margin({ top: 12 })
          .textAlign(TextAlign.Center)
        this.OverlayButton('重试', true, (): void => {
          this.loadModel();
        })
      } else {
        Text('正在准备 AI 模型')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(Palette.TEXT)
        Progress({ value: this.loadProgress * 100, total: 100, type: ProgressType.Linear })
          .width('100%')
          .color(Palette.ACCENT)
          .margin({ top: 24 })
        Text(`${this.stageLabel()} · ${Math.round(this.loadProgress * 100)}%`)
          .fontSize(13)
          .fontColor(Palette.TEXT_2)
          .margin({ top: 10 })
        Text('首次加载需要十几秒，之后常驻内存。')
          .fontSize(12)
          .fontColor(Palette.TEXT_3)
          .margin({ top: 6 })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({
      left: 32,
      right: 32,
      top: px2vp(this.topInsetPx) + 16,
      bottom: px2vp(this.bottomInsetPx) + 16
    })
    .backgroundColor(Palette.BG)
  }

  @Builder
  OverlayButton(label: string, primary: boolean, action: () => void) {
    Row() {
      Text(label)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(primary ? '#FFFFFF' : Palette.TEXT)
    }
    .width('100%')
    .height(46)
    .borderRadius(23)
    .justifyContent(FlexAlign.Center)
    .linearGradient(primary ?
      { angle: 135, colors: [['#5B7CFF', 0.0], ['#8B5CF6', 1.0]] } :
      { angle: 0, colors: [[Color.Transparent, 0.0], [Color.Transparent, 1.0]] })
    .backgroundColor(primary ? Color.Transparent : Palette.SURFACE_2)
    .border({ width: primary ? 0 : 1, color: Palette.HAIRLINE })
    .margin({ top: 12 })
    .onClick(() => {
      action();
    })
  }

  @Builder
  HistorySheet() {
    Column() {
      Text('对话记录')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(Palette.TEXT)
        .width('100%')
        .margin({ top: 8, bottom: 8 })
      if (this.messages.length === 0) {
        Column() {
          AppIcon({ iconName: 'chat', iconSize: 36, color: Palette.TEXT_3 })
          Text('还没有对话')
            .fontSize(14)
            .fontColor(Palette.TEXT_2)
            .margin({ top: 10 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List() {
          ForEach(this.messages, (m: ChatMessage) => {
            ListItem() {
              this.MessageBubble(m)
            }
          }, (m: ChatMessage) => m.id.toString())
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, bottom: px2vp(this.bottomInsetPx) + 16 })
  }

  @Builder
  SettingRow(label: string, hint: string, isOn: boolean, onChange: (on: boolean) => void) {
    Row() {
      Column() {
        Text(label)
          .fontSize(15)
          .fontColor(Palette.TEXT)
        Text(hint)
          .fontSize(12)
          .fontColor(Palette.TEXT_3)
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: isOn })
        .selectedColor(Palette.ACCENT)
        .onChange((on: boolean) => {
          onChange(on);
        })
    }
    .width('100%')
    .padding({ top: 12, bottom: 12 })
  }

  @Builder
  SettingsSheet() {
    Column() {
      Text('设置')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(Palette.TEXT)
        .width('100%')
        .margin({ top: 8, bottom: 4 })

      this.SettingRow('思考模式', '先推理再回答，更慢；切换后会清空当前对话',
        this.thinkingMode, (on: boolean): void => {
          this.thinkingMode = on;
          this.clearChat();
        })
      this.SettingRow('语音转写字幕', '语音提问先转写成文字，再结合画面回答',
        this.transcriptOn, (on: boolean): void => {
          this.transcriptOn = on;
        })
      this.SettingRow('语音播报', this.ttsReady ? '回答时用系统语音朗读' : '当前设备没有可用的语音引擎',
        !this.muted, (on: boolean): void => {
          this.muted = !on;
          this.speech.setMuted(this.muted);
        })

      Divider()
        .color(Palette.HAIRLINE)
        .margin({ top: 8, bottom: 12 })

      if (this.modelLine.length > 0) {
        Text(this.modelLine)
          .fontSize(12)
          .fontColor(Palette.TEXT_3)
          .width('100%')
      }
      Row() {
        AppIcon({ iconName: 'trash', iconSize: 16, color: Palette.TEXT })
        Text('清空对话')
          .fontSize(14)
          .fontColor(Palette.TEXT)
          .margin({ left: 6 })
      }
      .height(40)
      .padding({ left: 20, right: 20 })
      .borderRadius(20)
      .backgroundColor(Palette.SURFACE_2)
      .border({ width: 1, color: Palette.HAIRLINE })
      .margin({ top: 16 })
      .onClick(() => {
        this.clearChat();
        this.showSettings = false;
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: px2vp(this.bottomInsetPx) + 24 })
  }
}
