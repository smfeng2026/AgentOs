// 系统符号图标：用 SymbolGlyph 渲染，替代手绘 SVG 路径。
// 名字到 sys.symbol 资源的映射集中在这里。

function symbolOf(name: string): Resource {
  switch (name) {
    case 'mic':
      return $r('sys.symbol.mic_fill');
    case 'stop':
      return $r('sys.symbol.stop_circle_fill');
    case 'speaker':
      return $r('sys.symbol.speaker_wave_2_fill');
    case 'mute':
      return $r('sys.symbol.speaker_slash_fill');
    case 'image':
      return $r('sys.symbol.picture');
    case 'camera':
      return $r('sys.symbol.camera_fill');
    case 'trash':
      return $r('sys.symbol.trash');
    case 'history':
      return $r('sys.symbol.clock');
    case 'send':
      return $r('sys.symbol.paperplane_fill');
    case 'keyboard':
      return $r('sys.symbol.keyboard');
    case 'play':
      return $r('sys.symbol.play_fill');
    case 'pause':
      return $r('sys.symbol.pause_fill');
    case 'close':
      return $r('sys.symbol.xmark');
    case 'sparkle':
      return $r('sys.symbol.wand_and_stars_fill');
    case 'chat':
      return $r('sys.symbol.ellipsis_bubble');
    case 'wave':
      return $r('sys.symbol.waveform');
    case 'film':
      return $r('sys.symbol.film');
    case 'gear':
      return $r('sys.symbol.gearshape');
    case 'eye':
      return $r('sys.symbol.eye');
    case 'text':
      return $r('sys.symbol.doc_text');
    case 'check':
      return $r('sys.symbol.checkmark');
    default:
      return $r('sys.symbol.checkmark');
  }
}

@Component
export struct AppIcon {
  @Prop iconName: string = '';
  @Prop iconSize: number = 22;
  @Prop color: ResourceColor = '#F5F7FA';

  build() {
    SymbolGlyph(symbolOf(this.iconName))
      .fontSize(this.iconSize)
      .fontColor([this.color])
  }
}
