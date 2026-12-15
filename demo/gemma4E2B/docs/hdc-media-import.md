# 用 hdc 往手机导入媒体文件

适用：HarmonyOS 真机，`hdc` 已连接（`hdc list targets` 有设备）。

## 1. 落点决定命令

| 目标入口 | 设备路径 | 命令 | 文件名 | 实测 |
|---|---|---|---|---|
| 图库（照片 / 视频） | `/storage/cloud/100/files/Photo/<n>/` | `mediatool send` | 改成 `IMG_*` / `VID_*`，原名作为 display name 保留 | 视频 4 条已显示 |
| 文件 App › 音频 | `/storage/media/100/local/files/Docs/Sounds/` | `hdc file send` | 保留原名 | 6 条已显示 |
| 文件 App › 文档 | `/storage/media/100/local/files/Docs/Documents/` | `hdc file send` | 保留原名 | 文件 App「文档」分类**不收录**，需按目录浏览 |

`hdc` 路径（DevEco 自带）：

```bash
HDC=/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc
$HDC list targets                       # 确认设备
```

## 2. 图片 / 视频 → 图库

```bash
# 1) 先推到设备可读目录
$HDC file send /path/to/a.jpg /data/local/tmp/a.jpg

# 2) 送入媒体库（移动，源文件会消失）
$HDC shell "mediatool send /data/local/tmp/a.jpg"
# 返回 file://media/Photo/7/IMG_1797303693_000/a.jpg 即成功

# 3) 核验
$HDC shell "mediatool query a.jpg"      # find 1 result + 落盘路径
$HDC shell "ls /storage/media/100/local/files/Photo/*/"
```

批量：

```bash
for f in *.jpg; do
  $HDC file send "$f" "/data/local/tmp/$f"
  $HDC shell "mediatool send /data/local/tmp/$f"
done
```

## 3. 音频 → 文件 App「音频」

```bash
DEST=/storage/media/100/local/files/Docs/Sounds
$HDC file send /path/to/a.wav "$DEST/a.wav"
$HDC shell "ls -l $DEST"
$HDC shell "aa force-stop com.huawei.hmos.files"   # 刷新索引
```

文件 App 的「音频」分类直接读这个目录，文件名原样显示。

## 4. 删除

```bash
# 媒体库条目（图库里的）
$HDC shell "mediatool delete file://media/Photo/7/IMG_1797303693_000/a.jpg"

# 普通目录文件
$HDC shell "rm -f /storage/media/100/local/files/Docs/Sounds/a.wav"
```

## 5. 踩坑

1. **`mediatool send` 对音频无效于文件 App**：会落到 `/storage/*/files/Audio/<n>/AUD_*.wav` 并改名，文件 App「音频」分类显示「没有文件」。音频必须放到 `Docs/Sounds/`。
2. **`mediatool send` 是移动不是复制**：源文件消失，要保留就先 copy。
3. **直接放 `Pictures/` 不会出现在文件 App「图片」分类**，也不会自动进图库；图片走 `mediatool send`。
4. **`Docs/Documents/` 的文件不出现在文件 App「文档」分类**（分类靠索引，不靠目录扫描），只能在「我的手机 › Documents」按目录看。
5. **改完要重启文件 App / 图库**才刷新：
   ```bash
   $HDC shell "aa force-stop com.huawei.hmos.files"
   $HDC shell "aa start -b com.huawei.hmos.files -a EntryAbility"
   ```
   图库：`com.huawei.hmos.photos` / `com.huawei.hmos.photos.MainAbility`。
6. **应用沙箱不可写**：`/data/app/el2/100/base/<bundle>/haps/entry/files` 属应用 uid，hdc（shell，uid 2000）写入报 permission denied。
7. **`/storage/cloud/100` 与 `/storage/media/100` 是同一 hmdfs 挂载**（`mount` 可查），不是云端；路径差异只影响索引规则，不影响磁盘占用。
8. 传输速率参考：USB 直连约 10–25 MB/s。

## 6. 目录对照

```
/storage/media/100/local/files/
├── Docs/
│   ├── Sounds/            ← 文件 App「音频」
│   ├── Documents/         ← 文件 App「我的手机 › Documents」
│   ├── Download/          ← 文件 App「下载」
│   └── Desktop/
├── Pictures/              ← 仅目录，不进「图片」分类
├── Videos/
└── Photo/<n>/             ← 媒体库图片/视频实际落点（图库读取）
```
