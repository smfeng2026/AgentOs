import { LiveIslandScene } from '../scene/LiveIslandScene';

@Entry
@Component
struct WechatScene {
  build() {
    Column() {
      LiveIslandScene()
    }
    .width('100%').height('100%')
  }
}
