# 此手机：独立更新 Codex 引擎

在「此手机 › 运行环境」查看已安装的 Codex、Linux 和 Pocket 助手。版本取自实际的 `--version`、Linux 的 `os-release`（没有它时用已安装镜像修订号）和 `--build-info`。查看版本不请求更新源。没有装好基础环境时仍走原来的首次安装。

## 仅供 QA

只有调试构建、包名以 `dev.codexpocket.app.qa` 开头且 APK 内含该架构的 `engine-feed.json` 时，才允许检查和切换引擎。正式包不会读取更新源或选择这些候选文件。不要在完成下方真机验收之前修改 `PhoneEngineUpdates.allowed`。

1. 点击「检查引擎更新」，展开「更新说明」。只有兼容且序号高于本机已接受序号的包才可安装。
2. 点击「下载并安装引擎」。下载支持断点续传，只取五个运行时文件。安装器在新的 HOME、CODEX_HOME 和助手状态目录中检查版本，完成 Codex app-server 的 initialize / initialized 握手，并启动临时助手。临时探测和试启动都要求协议为 1、回环监听已就绪，且助手报告的 CLI 已上线。临时探测不带真实服务密钥。
3. 通过后等待下次空闲冷启动。不会为了更新结束当前任务。启动与切换使用同一把运行时锁，持有助手进程、旧端口仍在监听、助手健康探测有响应、登录中、切换服务中或项目传输中都不试切。试启动完成前保留旧选择；失败或中断恢复旧选择。
4. 「恢复上一个版本」同样先探测，等待冷启动。最近 12 条检查和切换结果可在「更新日志」查看，不写进程输出和账号信息。

`linux/engines/selection.json` 以原子替换保存当前、上版、待试、试启动标志和已接受的最高序号。槽位名为签名清单里的包摘要；`base` 由现有基础安装解析。更新不改写 `linux/current-runtime`，不安装 Ubuntu，不替换用户目录、任务状态或账号。恢复引擎只恢复可执行文件，不回滚业务数据，因此不允许发布会让上版无法读取旧数据的组合。

Runtime Host 记录首次启动的 CLI 路径。更新时，PRoot 将已验证的候选目录挂到原来的运行时路径，助手、CLI 和 code-mode-host 都从同一版本加载。这样升级和回退无需清除助手的启动记录。切换后，沙箱能力按实际引擎目录重新验证。

## 生成测试包

先准备独立测试源、本地受控的 P-256 QA 签名密钥和发行说明。使用 Python 3.11+ 与 cryptography。从仓库根目录执行。示例变量均指向已准备的测试输入；输出目录须为新路径。用仓库现有的 Zig 路径构建辅助程序，版本必须与实际编译产物一致。

```bash
scripts/android-native/build-phone-runtime.sh "$SOURCE" "$TARGET" "$LOGS"
python scripts/android-native/fetch_official.py --abis arm64-v8a --cache "$CACHE" --offline --output "$STAGED"
python scripts/android-native/package_agent.py --abis arm64-v8a --target-dir "$TARGET" --output "$STAGED" --version "$HELPER_VERSION"
python scripts/android-native/package_phone_engine.py --staged "$STAGED" --output "$OUTPUT" --abi arm64-v8a \
  --minimum 99 --serial "$SERIAL" --rootfs "$ROOTFS_REVISION" --base "$QA_HTTPS_BASE" \
  --qa-key "$QA_KEY" --notes "$NOTES"
```

`ROOTFS_REVISION` 取基础环境 `manifest.json` 的 `rootfsRevision`（旧版为 `revision`），`minimum` 是最低 Android 客户端 versionCode。Codex 与 code-mode-host 必须匹配同一份 `official.lock.json`。新版本须使用递增的 serial 和不可变的包 URL。索引签名为 ECDSA P-256/SHA-256，对原始 UTF-8 payload 签名，签名为 DER，签名与 payload 各用 Base64 编码。协议当前为 1。

只将 `engine-feed.json` 放入 QA bootstrap 的 `assets/phone-linux/arm64-v8a/`，由 `pocketOnDeviceRuntime` 随测试 APK 固定公钥和地址。以后同一测试源沿用公钥。获得分发授权后，先在 QA HTTPS 目录提供 `phone-engine-<serial>-arm64-v8a.zip`，再原子替换 `engine-arm64-v8a.json`。脚本不上传文件。公钥配置不由服务器下发，私钥不放入输出、APK 或仓库。

## 在 ARM64 手机上复测

使用独立调试包 `dev.codexpocket.app.qa` 和配套的 AndroidTest APK。将锁定的基础环境包（命名为 `base.zip`）、签名索引 `engine-arm64-v8a.json` 和对应的 `phone-engine-<serial>-arm64-v8a.zip` 放入该调试包私有目录 `files/signed-engine-qa/`。基础版和候选版的 CLI 版本须不同。

```bash
adb -s "$ANDROID_SERIAL" shell am instrument -w -e engineQa true \
  -e class dev.codexpocket.app.PhoneEngineDeviceTest \
  dev.codexpocket.app.qa.test/androidx.test.runner.AndroidJUnitRunner
```

检查输出中的三行 `same state: CLI ... online` 依次对应基础版、候选版、基础版，最终须有 `OK (1 test)`。每次执行都新建临时环境；三次启动使用同一份助手状态和同一个端口。用例还会注入忙碌和启动失败，验证项目写入、Linux 标记和配置保留。测试从本地读取压缩包，不能证明线上下载、真实任务不中断或已登录账号兼容。

## 发布闸门

合成签名样本、JVM 文件测试与 Robolectric 渲染不能替代真机。正式渠道仍关闭，须在真实 ARM64 手机上记录：

- 旧版已配对、已有登录和自定义服务、已存在会话、任务、项目与用户安装 Linux 包的初始状态。
- 忙碌时安装不打断任务，空闲冷启动后 Codex、助手、Runtime Host 和 code-mode-host 实际可用；仅引擎包发生下载。
- 错签、错误架构、过低客户端、协议不符、网络中断、损坏包、握手失败、启动失败及切换时进程中断均不会破坏旧环境。
- 升级和主动恢复后重新读取旧会话、继续工作、核对项目、模型配置、登录、配对和 Linux 工具。验证上版可读新版写入的数据。
