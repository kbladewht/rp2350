# PIO-USB Raw USB Capture

此文档说明如何构建、烧录并使用最新 Pico-PIO-USB 的 raw USB 捕获功能。

## 功能说明

捕获固件通过 PIO/DMA 在自定义 RP2040 的 PIO-USB GPIO11/12 上采样 D+、D−，采样结果通过板上的原生 USB CDC 端口发送给浏览器抓包界面。抓包界面支持：

- 查看原始 D+ / D− 波形
- 解码 USB packet 和 transaction
- 查看 packet 字段
- 放大位级波形
- 使用 ACK trigger 做连续抓包和延迟统计
- 导出当前抓包为 JSON

raw 捕获固件使用 `USB_PACKET_CAPTURE_DEBUG=ON` 构建，不是普通串口日志模式。

抓包页面默认只保留有效的 Token/Data/Handshake packet；SOF 和带有 CRC、
PID、长度或 stuffing 诊断的异常候选不会进入 packet 列表，减少无用波形。

## 环境

在仓库根目录下使用 UCRT64/MSYS2：

```bash
cd /d/project/GitHub/rp2350
export PATH="/c/msys64/ucrt64/bin:/opt/qmk/bin:/usr/bin:$PATH"
```

需要：

- UCRT64/MSYS2 中的 `cmake`
- ARM GNU toolchain（`arm-none-eabi-gcc`）
- Python 3，用于启动抓包页面
- Chrome 或 Edge 等支持 Web Serial 的浏览器

## 构建捕获固件

只构建：

```bash
./build_usb_device40.sh --capture
```

清理后构建：

```bash
./build_usb_device40.sh --clean --capture
```

构建完成后，抓包 UF2 位于：

```text
out/usb_device-pico-capture.uf2
```

普通固件仍可使用：

```bash
./build_usb_device40.sh
```

普通固件输出为：

```text
out/usb_device-pico.uf2
```

切换普通固件和捕获固件时，建议重新运行对应命令；构建脚本会重新配置
`USB_PACKET_CAPTURE_DEBUG`。

构建脚本使用 `PICO_BOARD=pico` 和 RP2040 平台。自定义板的 PIO-USB
D+ 为 GPIO11，D− 为 GPIO12。

## 烧录

### 自动烧录

如果设备正在运行且已有 CDC 串口，脚本会尝试发送 `dfu`，然后等待 UF2
盘并复制固件：

```bash
./build_usb_device40.sh --capture --flash
```

设置等待时间（秒）：

```bash
./build_usb_device40.sh --capture --flash --timeout 60
```

如果没有检测到串口或自动进入 DFU 失败，脚本会继续等待 UF2 盘。此时可手动按住
BOOT，连接或重启设备，使 RP2040 出现 UF2 盘。

### 手动烧录

1. 进入 RP2040 BOOTSEL/UF2 模式。
2. 等待 UF2 盘出现。
3. 将以下文件复制到 UF2 盘：

```text
out/usb_device-pico-capture.uf2
```

复制完成后，设备会自动重启。

## 启动抓包页面

在仓库根目录启动本地静态服务器：

```bash
cd waveshare/RP2350-USB-A/RP2350-USB-A/capture-gui
python3 -m http.server 8000
```

然后使用 Chrome 或 Edge 打开：

```text
http://localhost:8000/
```

不要直接双击打开 `index.html`，应通过本地 HTTP 页面使用 Web Serial。

页面的 `favicon.ico 404` 仅表示浏览器未找到站点图标，不影响抓包；本地页面已使用空 favicon 数据避免该请求。

如果浏览器已发送 STATUS，但设备完全没有返回，且当前 UF2 是旧版抓包固件，请重新生成并烧录最新 UF2；最新固件在 CDC 收到数据时会直接调用抓包协议处理，不再只依赖主循环轮询。

抓包固件在捕获模式下还会屏蔽 joystick/HID 的文本诊断，避免普通 HID 文本日志混入二进制抓包协议。

抓包协议响应写入 CDC TX FIFO 后会立即调用 `tud_cdc_write_flush()`，避免小于 64 字节的 STATUS 响应一直停在 FIFO 中。

调试日志默认关闭；需要串口命令跟踪时，打开：

```text
http://localhost:8000/?debug=1
```

## 抓包操作

1. 将捕获固件烧录到板子。
2. 确保 PIO-USB 口（GPIO11/12）连接目标 USB 设备。
3. 打开抓包页面并点击 **Connect**。
4. 在串口选择框中选择板子的 CDC 串口。
5. 点击 **Arm** 或 **Resume**。
6. 插入、枚举或操作目标 USB 设备。
7. 捕获冻结后，页面自动读取并显示抓包数据。
8. 在 packet 列表中选择一个 packet，可查看对应 transaction 和波形。

捕获状态：

- `idle`：未采样
- `armed`：等待下一次非 SOF 的 host transaction 后开始采样
- `frozen`：采样已冻结，可读取和查看

抓包页面支持：

- 选择 packet 查看字段
- 放大波形查看位级边沿
- **Copy current capture** 导出 JSON
- **Start continuous capture** 启用 ACK trigger 后重复抓取
- **Stop continuous capture** 停止连续抓取并保留统计

## ACK trigger 和连续抓包

**Start continuous capture** 会启用 IN DATA + ACK trigger。适合：

- 对完整、无错误的 IN -> DATA -> ACK transaction 做连续采样
- 查看 Full Speed / Low Speed 的 ACK 延迟统计
- 观察从 DATA 的 EOP SE0->J 到 ACK 起始 J->K 的间隔

停止连续抓包不会清除已收集的统计。

## PIO-USB 引脚

默认 PIO-USB 引脚配置为：

- D+：GPIO11
- D−：GPIO12

自定义板上还应检查：

- D+ / D− 是否使用正确的 22 Ω 串联电阻。
- PIO-USB 主机口是否有足够的供电和公共地。
- 目标设备是否为 USB 2.0 Full Speed；当前抓包采样支持 FS 和 LS。
- 若目标设备需要 VBUS，确认板上是否能给目标设备供电。
- 如果目标设备本身是低速设备，确认是否走了正确的 LS 上拉；不要只检查 D+ 对地。

### USB 速度、电阻和上下拉

USB 2.0 主机端和设备端的典型电气要求如下：

| 速度 | 设备端上拉 | 主机端下拉 | 数据线串联电阻 |
|---|---|---|---|
| Low Speed，1.5 Mbps | D− 对设备 3.3 V 上拉约 1.5 kΩ | D+、D− 各约 15 kΩ 下拉到地 | D+、D− 各约 22 Ω |
| Full Speed，12 Mbps | D+ 对设备 3.3 V 上拉约 1.5 kΩ | D+、D− 各约 15 kΩ 下拉到地 | D+、D− 各约 22 Ω |

说明：

- 设备端上拉应由目标 USB 设备提供，通常位于设备内部。
- 主机端 D+、D− 下拉约 15 kΩ，是主机空闲时识别设备速度的常见硬件要求。
- 主机端不要给 D− 或 D+ 再接额外的 1.5 kΩ 上拉，否则可能干扰设备识别。
- D+、D− 的 22 Ω 串联电阻应尽量靠 USB 数据口放置，用于抑制边沿过冲和振铃。
- 上述数值是常见 USB 2.0 低速/全速原理图参考值；实际应以所用主机口硬件设计和芯片手册为准。
- Dell KB216 等低速键盘应使用 D− 上拉；若键盘内部上拉缺失或异常，通常需要修复键盘设备端硬件，而不是在 RP2040 主机端补上拉。

采样以 48 MHz 捕获 Full Speed，以 6 MHz 捕获 Low Speed。

### Gamepad / joystick 的抓包与正常使用区别

抓包成功只证明 PIO-USB 主机端收到了合法的 USB 数据，不代表板子已经把 gamepad
透传成 Windows 可用的 gamepad。

- 当前固件的 PIO-USB 端会枚举 HID、解析 report descriptor，并把 joystick/gamepad
  的原始报告打印到 CDC 日志。
- 当前固件面向 PC 的原生 USB 设备只声明了 keyboard HID；配置中没有 gamepad
  HID report descriptor，也没有把输入报告映射到 native USB 的 gamepad endpoint。
- 因此抓包看到合法的 IN -> DATA1 -> ACK 可以正常，但连接到 PC 的设备仍可能只
  是 keyboard HID，摇杆不会被 Windows 当作 gamepad 使用。
- 如果需要让摇杆在 PC 上正常使用，应在 native USB 侧增加 gamepad HID descriptor，
  并把 PIO-USB 收到的 report 转发到对应 native HID endpoint；仅抓包或打印日志
  不会实现透传。

当前固件已新增 native USB gamepad HID interface，并在收到 11 字节
`hid_gamepad_report_t` 时转发到第二个 HID interface。仍需使用最新抓包 UF2
重新烧录并重新枚举设备：

```bash
./build_usb_device40.sh --capture --flash
```

注意：本工程当前 gamepad 描述符预期为 `VID_CAFE&PID_4005`（CDC=0x4001、
HID=0x4004）。如果设备管理器看到的是 `PID_4009` 或其他 PID，说明当前枚举的
不是这个最新固件；请先确认串口和板子唯一且完全拔插后重新枚举。

重新枚举后，Windows 设备管理器应同时看到原有 keyboard HID 和新增的 gamepad
HID。若源 gamepad 的报告长度或字段布局不是 TinyUSB 标准的 11 字节格式，
仍需要按该设备的实际 report descriptor 做字段映射。

当前实现还会把标准 hat 字段中超出 1~8 的值归一化为
`GAMEPAD_HAT_CENTERED`（0），避免源设备使用 15 表示未按方向时，Windows
忽略或拒绝整个游戏控制器报告。

为避免 native USB 端点忙时直接丢弃报告，当前实现会保留最新一份标准
gamepad report，并在 `joystick_hid_task()` 中等待 `tud_hid_n_ready(1)` 后再发送。

native HID 提交失败时不会清除 pending report；只有 `tud_hid_n_report()`
成功时才标记为已发送，下一轮 core0 task 会继续重试。

Gamepad HID interface 的 iInterface 字符串已单独定义为索引 6，避免接口描述符
引用不存在的字符串。

若源设备的 report descriptor 是 Report ID 75 + 8 字节报告，native HID
gamepad descriptor 也应使用对应的 Report ID 和 5 个轴、hat、16 个按键布局，
不能沿用无 Report ID 的标准 11 字节 gamepad 模板。

native HID outbound report 与源设备 payload 保持一致：Report ID 75 后面发送
8 字节 payload，不要再发送标准 11 字节 `hid_gamepad_report_t` 结构。

当前设备不声明独立 Z轴；native HID descriptor 已改为 4 个轴
（X、Y、Rz、Rx）并保留 hat 和 16 个按键。源报告 byte2 不再映射为 Z轴，
而是忽略。这样可避免未使用的 Z轴在 joy.cpl 中自漂移。

末字节 `C0` 是按钮位图的高字节，不是 D-pad 或摇杆位置。只要 source
hat 字段为 0 或非 1~8 的值，native HID 会输出 hat centered，不会把右下角
当成最大值。

当前设备的轴范围是无符号 `0~255`，中心为 `0x7F`。native HID
descriptor 已改为 logical/physical 0~255，不能再使用有符号 `-127~127`
范围，否则 Windows 会把 `0x7F` 当成最大值。

回中值：

- 源设备原始轴字节：`0x7F`
- Windows joy.cpl 显示：应为 `0.00`
- 不应把 `0x7F` 当作 +127 或直接当作最大值

为避免 Windows 缓存旧 HID descriptor，当前 native USB 已改为
`VID_CAFE&PID_400A`。重新烧录后必须完全拔插板子 native USB，不能只按
RESET；重新枚举后应出现新的 `PID_400A&MI_03` gamepad。

回中问题应看前四个轴字节，不看末尾按钮字节。日志中的
`7F 7F 7F 7F 00 30 C0` 表示两轴已回到 0x7F，hat 为 0，只有按钮位图变化；
不是摇杆未回中。

参考 OpenStickCommunity/GP2040-CE：

- 标准 HID gamepad 使用 32 个按钮、4 个 8-bit 轴（X/Y/Z/Rz）和 4-bit hat。
- GP2040-CE 的内部报告按 X/Y/Rx/Ry 的高字节排列，再映射到 HID；它不会
  把未知的源设备字节直接套用标准模板。
- 对当前设备，已确认实际需要的是 4 个轴（X/Y/Rz/Rx）、16 个按钮和 hat，
  源报告 byte2 不映射为 Z轴。
- 因此不能用 GP2040-CE 的某个专用控制器驱动直接套到这台设备；必须以源设备
  的 report descriptor 和实际报告字节为准。

抓包按物理 5、6 的结果是按钮位图 `C000`，对应源设备按钮位 15/16。
源设备 descriptor 的普通按钮字段只有 12 个。报告中的高位 C0 属于
vendor/剩余字段，不属于 HID 按钮，native HID 按钮位图限制为低 12 位。
因此不会再把 C0 显示为 HID 按钮 15/16。

物理 1/2 在抓包中没有产生新的报告位变化，不能由固件凭空生成；
只有源设备实际发送对应按钮位时才能透传。

最新捕获仍是 `C000`，与按物理 5/6 的捕获一致；这说明当前捕获文件未分离
物理 1/2 与物理 5/6 的按键事件，或抓取时没有触发独立的按键报告。
需要分别清空、Arm、单独按物理 1，再另一次单独按物理 2，不能合并在同一份
捕获中判断。

如果物理按钮 1、2 在源设备报告中始终没有任何位变化，不能仅靠透传固件
把它们凭空映射到 Windows 按钮；需要源设备 report descriptor 或源设备本身
的报告位确认。

由于源设备空闲 Z 轴原始值稳定为约 0x82（130），而不是标准中心 0x7F，
透传时对 Z 轴减去该硬件中心偏移，避免 joy.cpl 在未操作时显示 Axis2 为
-0.99。该校准只作用于 Z轴；若设备型号或固件不同，应重新测量空闲值。

串口中的高频 `[joystick 1:0]` 原始报告日志已关闭，保留 mount、heartbeat、
device/host 状态和 HID descriptor 诊断，避免日志淹没实际问题。

普通固件现改为只在 HID report 内容变化时打印一次 `[joystick 1:0]`
日志，按键和轴变化时可见，持续相同的报告不再重复输出。

普通固件会缓存 HID report descriptor，并在 mount 后延迟约 5 秒重放一次，
串口晚打开时也能看到完整的 `[HID] report descriptor <N> bytes: ...` 行。

descriptor 重放使用整行输出并屏蔽同一时间段的 heartbeat/HOST 日志，
避免 CDC TX 缓冲和其他日志把长行截断。

最新 descriptor 输出改为固定 16字节一行，例如：

```text
[HID] report descriptor 101 bytes:
[HID] desc 000-015: ...
[HID] desc 016-031: ...
```

若重新烧录后 native HID 显示“无法启动（Code 10）”，不要继续增加
descriptor 字段或调整按钮位；应先恢复与源设备 report 格式一致的最小
descriptor：无 Report ID、5轴、1字节 hat（含 padding）、12按钮、8字节报告。

每行独立 flush，可通过行号拼接完整 descriptor；不要把两个重复的整行
直接拼接成 202 字节。

最新普通 UF2 使用固定宽度行输出：

```text
[HID] report descriptor 101 bytes:
[HID] desc 000-015: ...
...
```

最新修正固件会发送与源设备一致的 8 字节 HID report payload，并在末尾发送
实际的 16 位按键位图；不要再把标准 11 字节结构的额外 3 字节发送给 Windows。

## 注意事项

- 当前源码已引入精简版 HID descriptor parser，按完整 descriptor 的
  Usage、Report Size、Report Count、Logical Min/Max、Report ID 和 bit offset
  解析 source report，不再固定读取前 8 字节的固定位置。
- 该 parser 只负责最小化 joystick/gamepad usage 映射；复杂 expression、
  mapping UI、relative 累积等能力仍未移植。

- PIO-USB host 的报告处理没有按“只有前 8 字节有效”过滤：只要收到报告，
  `joystick_hid_process_report()` 就会把全部可用字节交给映射逻辑。
- 原始 host HID 报告不会被裁掉为只有前 8 字节；超过 8 字节时也不会丢弃
  后续字段，当前 8 字节映射只读取前 8 字节。
- 如果源设备使用多个 HID interface 或 report ID，当前回调按 TinyUSB
  `instance` 分别调用；没有统一丢弃某个 instance 的逻辑。

- 捕获固件会屏蔽普通模式的文本心跳、连接状态和 HID 日志，CDC 端口用于二进制抓包协议。
- 如果抓包固件没有响应，重新烧录最新的 `usb_device-pico-capture.uf2`；CDC 协议处理已不再要求端口先报告 DTR/connected。
- 不要在抓包固件运行时把串口终端当普通文本日志使用。
- 捕获固件需要保留 PIO、DMA 和部分 RAM 资源；正常 HID/CDC 固件请使用普通构建。
- 如果抓包页面连接后没有数据，先确认：
  1. 当前烧录的是 `usb_device-pico-capture.uf2`
  2. 页面选择的是板子的 CDC 串口，而不是其他 COM 口
  3. 目标设备连接在 PIO-USB 的 GPIO11/12 口
  4. 目标设备插入或操作发生在 **Arm** 后

## 相关源码

- 构建入口：[build_usb_device40.sh](build_usb_device40.sh)
- 捕获协议：[capture-gui/protocol.md](waveshare/RP2350-USB-A/RP2350-USB-A/capture-gui/protocol.md)
- 页面说明：[capture-gui/README.md](waveshare/RP2350-USB-A/RP2350-USB-A/capture-gui/README.md)
- 捕获固件协议实现：
  [capture_cdc.c](waveshare/RP2350-USB-A/RP2350-USB-A/examples/host_hid_to_device_cdc/capture_cdc.c)
- Pico-PIO-USB 捕获实现：
  [usb_capture.c](waveshare/RP2350-USB-A/RP2350-USB-A/src/usb_capture.c)
