# 在 iPhone 上安装 1.0.1 测试版

下载发布页的 `Codex-Pocket-1.0.1-iphoneos-unsigned.ipa` 和 `resign-preview-ios.py`，放入 Mac 的“下载”文件夹。这是 iOS 18 及以上版本的真机包。签名需要 Xcode、Python 3，以及能注册 App Group 的 Apple Developer Program 团队。免费 Personal Team 无法配置此版本启动时使用的共享容器。

## 为这台手机准备描述文件

1. 在团队中登记 iPhone 的 UDID。注册三个属于自己的 App ID，例如 `com.example.pockettest`、`com.example.pockettest.widgets` 和 `com.example.pockettest.share`。保留后两个标识符的后缀。
2. 给三个 ID 启用同一个 App Group，例如 `group.com.example.pockettest`。主程序、小组件和分享扩展通过它读写同一份笔记。
3. 为三个 ID 分别生成开发描述文件，都选中这部手机和同一张 Apple Development 证书。也可以使用同一张 Apple Distribution 证书和三个 Ad Hoc 描述文件。在 Mac 钥匙串内安装对应的签名身份，将三个描述文件分别命名为 `app.mobileprovision`、`widgets.mobileprovision` 和 `share.mobileprovision`，放在 `~/Downloads/pocket-profiles/`。

要测试远程通知，需先为主程序 ID 启用 Push Notifications，并让推送服务使用你团队的 App ID 和相应的 APNs 环境。只测试配对、对话和笔记可以跳过推送配置。

## 签名并安装

在终端运行 `security find-identity -v -p codesigning`，复制与描述文件匹配的 40 位证书 ID。将下面的 `YOUR_CERTIFICATE_ID` 和 App Group 替换成自己的值。

```sh
cd ~/Downloads
python3 resign-preview-ios.py Codex-Pocket-1.0.1-iphoneos-unsigned.ipa \
  --identity YOUR_CERTIFICATE_ID --profiles pocket-profiles \
  --group group.com.example.pockettest --output Pocket-test-signed.ipa
```

用数据线连接 iPhone，在手机上信任这台 Mac。运行 `xcrun devicectl list devices`，将下面的 `YOUR_DEVICE_ID` 替换成设备标识符。

```sh
work=$(mktemp -d)
ditto -x -k ~/Downloads/Pocket-test-signed.ipa "$work"
xcrun devicectl device install app --device YOUR_DEVICE_ID "$work/Payload/CodexPocket.app"
```

如果 iPhone 提示需要开发者模式，到“设置 → 隐私与安全性 → 开发者模式”启用，重启并确认。打开 Pocket 后按提示配对；从其他 App 分享一段文字到 Pocket，可以在笔记和小组件中查看它。
