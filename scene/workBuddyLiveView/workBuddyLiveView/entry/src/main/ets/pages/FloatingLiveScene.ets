import { LiveIslandScene } from '../components/LiveIslandScene';

@Entry
@Component
struct FloatingLiveScene {
  build() {
    Column() {
      LiveIslandScene({ floating: true })
    }
    .width('100%').height('100%')
  }
}
