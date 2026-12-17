@Entry
@Component
struct Index {
  build() {
    Column() {
      Text('Bellnote')
        .fontSize(30)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1F2321')
      Text('鸿蒙原生版启动中')
        .fontSize(15)
        .fontColor('#6F6A5E')
        .margin({ top: 12 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('#F6F1E7')
  }
}
