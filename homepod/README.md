# HomePod 独立播放时显示同步歌词

Mac 和 HomePod 需要在同一局域网。首次启动时允许访问本地网络。只有一台 HomePod 时自动连接并记住设备标识的摘要。首次发现多台设备时，从菜单栏 ♪ 的 HomePod 子菜单选择。也可以在这里关闭自动跟随或重新连接。

- 本机正在播放的音乐优先，包括 Spotify、Apple Music、系统「正在播放」中受支持的播放器，以及从 Mac 发起的 AirPlay 投放。本机暂停或关闭后，会跟随正在播放的 HomePod。
- 读取程序只通过 Bonjour 和 AirPlay 2 的媒体控制通道获取元数据，不发送播放、跳转或音量指令，不保存配对凭证。只支持当前局域网允许直接连接的 HomePod。
- 进度根据设备的播放时间戳推算。信号过期后停止使用旧进度。播放源切换和暂停最多需要等待下次轮询。每首歌的歌词时间轴来自 LRCLIB，原始时间轴有偏差时可用 ♪ 菜单微调，按歌名和歌手保存。
- 歌曲资料会沿用应用现有的 LRCLIB、Apple 和 Deezer 查询逻辑，启用 AI 后还会按原配置请求配色。多人共享 HomePod 时也会识别他人播放的曲目。需要时可在 ♪ 菜单关闭自动跟随。

## 在 Apple 芯片 Mac 上重新编译

在项目根目录执行以下命令。需要 Xcode 命令行工具和 Python 3.12。建议将源码复制到非云同步目录构建，防止 Finder 附加的属性干扰签名。

```sh
python3.12 -m venv build/pod-venv
build/pod-venv/bin/python -m pip install --only-binary :all: -r homepod/requirements.txt
POD_PYTHON="$PWD/build/pod-venv/bin/python" ./build.sh --zip
```

编译结果在 `build/homepod/`。应用包包含 [pyatv](https://github.com/postlund/pyatv) 和 Python 运行环境，安装后不依赖构建目录。HomePod 版只编译构建机的架构。未设置 POD_PYTHON 时，运行原始命令仍生成不含 HomePod 的双架构版本。

## 离线测试

```sh
mkdir -p build
sed -n '/^struct Song:/p' app/main.swift > build/Song.swift
swiftc -swift-version 5 build/Song.swift app/homepod.swift test/homepod/main.swift -o build/pod-tests
build/pod-tests
```
