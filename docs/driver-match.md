# 驱动匹配证据 — DS544157 / n2ya116w.exe（Gate B）

**结论：Gate B 通过（DAX3）。** 本机匹配的 Dolby DAX3 调音 XML 已找到，INF 设备绑定链完整。

## 1. 本机实测硬件（阶段 A）

| 项目 | 值 |
|---|---|
| 机型（DMI） | 20T3A15GCD — ThinkPad X13 Gen 1，Intel 版（20T3 前缀） |
| PCI 音频 | 8086:02c8，子系统 Lenovo 17aa:22af，驱动 sof-audio-pci-intel-cnl |
| Codec | Realtek **ALC257**，Vendor Id 0x10ec0257，Subsystem Id 0x17aa22af |
| HDA 硬件 ID 形式 | `HDAUDIO\FUNC_01&VEN_10EC&DEV_0257&SUBSYS_17AA22AF`（及 INTELAUDIO 同款） |

## 2. 官方驱动包

| 项目 | 值 |
|---|---|
| 支持页 | DS544157（Intel X13 Gen 1，20T2/20T3） |
| 支持页 URL | https://pcsupport.lenovo.com/gb/en/products/laptops-and-netbooks/thinkpad-x-series-laptops/thinkpad-x13-type-20t2-20t3/downloads/ds544157-realtek-audio-driver-for-windows-10-version-1809-or-later-thinkpad |
| 直接下载 | https://download.lenovo.com/pccbbs/mobiles/n2ya116w.exe |
| 文件名 | n2ya116w.exe |
| 版本 | Realtek Audio **6.0.9045.1**（官方 readme `driver/n2ya116w.txt` 确认；Issue Date 2021-02-05；exe Last-Modified 2021-02-05） |
| 大小 | 129,633,104 字节（与服务器 Content-Length 一致） |
| SHA256 | `cd6c8b856facf036ef46b7fb7bcace3d7b2a7c8088ce2624fb125180d9ff8d42` |
| readme 机型行 | ThinkPad X13 Gen 1 (Machine types: 20T2, 20T3) |

定位方法：支持页为 JS 动态页且对 curl 返回 Akamai 403，无法直接抓取下载列表；经 lenovo-drivers.com 的 20T2/20T3 历史索引定位到该包，readme 机型与本机 DMI 一致，exe 由 download.lenovo.com 官方直链下载并按 Content-Length 与 SHA256 校验。支持页当前版本号因上述原因未能直接抓取；本包版本以官方 readme 为准。

### 2.1 较新版本核对（最新兼容版检查）

另查到较新候选 n2ua114w.exe（Realtek Audio 6.0.9354.1，SHA256 `e70ce9ffe8f8830e83b0ab1bb456f7bb33b20c5d43e74d5e72fb9c80f673a98a`，其 readme 只列 X13 Yoga Gen 1 20SX/20SY）。
核对结果：其包内 `DEV_0257_SUBSYS_17AA22AF_PCI_SUBSYS_22AF17AA.xml` 与本包的同名文件**逐字节相同**（SHA256 同为 `c75e72f3…`，tuning_version 10，tuning_date 02/06/2020 15:19:45）。
因此新版驱动并未更新本机的调音参数，选用 DS544157 官方包（机型链最完整）作为转换输入，不影响调音内容。

## 3. 解包

- 工具：innoextract 1.9（standalone 二进制，`driver/tools/innoextract-1.9-linux/bin/amd64/innoextract`；本机的 7z 只能解出 PE 节，payload 是 Inno Setup 6 的 zlb 流，7z 打不开，需 innoextract）
- 命令：`innoextract -d driver/extracted driver/n2ya116w.exe`
- 结果：1039 个文件。注：早期在空间受限的预览环境解包时曾因 /tmp 写满只解出 833 个文件且报错 1 个 Cortana 语音模型文件，属预览环境问题；正式解包 1039 个文件完整，该文件亦在列，与 Dolby 调音无关。
- 仅解包，未运行任何安装程序。

## 4. 匹配链（INF → XML → 端点）

解包根目录：`driver/extracted/code$GetExtractPath$/`
Dolby 扩展目录：`Dolby/ext_thinkpad_AIO_rtk_19h1_20h1_v6.108.104.39/`

### 4.1 调音文件（DAX3 XML）

```
Dolby/ext_thinkpad_AIO_rtk_19h1_20h1_v6.108.104.39/DEV_0257_SUBSYS_17AA22AF_PCI_SUBSYS_22AF17AA.xml
```

- 大小 51,510 字节
- SHA256：`c75e72f358ddaf16751c4af186ae5d6e6f0184678557aba2f3641228974e8216`
- 文件名解析：DEV_0257 = Realtek codec 0x0257（ALC257）；SUBSYS_17AA22AF = Lenovo 子系统 17aa:22af；PCI_SUBSYS_22AF17AA = 同一子系统的小端表示
- XML 头：`xml_version 3.2.1`，`dtt_version 3.1.7`，`tuning_version 10`，`tuning_date 02/06/2020 15:19:45`
- `product = DAX 3 Windows`，`sku = DolbyAudioSpeakerSystem`
- 端点：1 个，`internal_speaker`，`operating_mode="normal"`，`fs="48000"`，`ch_count="2"`
- Profiles：dynamic、game、movie、music、off、voice（各 1 个）

### 4.2 INF 设备绑定（dax3_ext_rtk.inf，DriverVer 01/07/2021, 6.108.104.39）

| 行 | 内容 |
|---|---|
| 97 | `%Device.ExtensionDesc% = DeviceExtension_Install_DolbyAudioSpeakerSystem,HDAUDIO\FUNC_01&VEN_10EC&DEV_0257&SUBSYS_17AA22AF` |
| 98 | `%Device.ExtensionDesc% = DeviceExtension_Install_DolbyAudioSpeakerSystem,INTELAUDIO\FUNC_01&VEN_10EC&DEV_0257&SUBSYS_17AA22AF` |
| 380 | `DEV_0257_SUBSYS_17AA22AF_PCI_SUBSYS_22AF17AA.xml = 222`（[SourceDisksFiles]，随安装复制） |
| 466 | `DEV_0257_SUBSYS_17AA22AF_PCI_SUBSYS_22AF17AA.xml`（CopyFiles 调音文件清单） |

- 安装节 `DeviceExtension_Install_DolbyAudioSpeakerSystem` 与 XML 的 sku `DolbyAudioSpeakerSystem` 一致。
- INF 同时覆盖 HDAUDIO 与 INTELAUDIO 两种总线形式；本机走 Intel SST（INTELAUDIO），亦在列。
- 本包直接提供 DAX3 XML，DAX2 INF 预设不作为输入。

### 4.3 判定

- 机型链：DMI 20T3 → DS544157（20T2/20T3）→ readme 列出 X13 Gen 1 20T2/20T3 ✓
- Codec 链：实测 0x10ec0257 + 子系统 0x17aa22af → INF 第 97/98 行精确绑定 ✓
- 参数文件链：INF 第 380/466 行复制并引用同名 XML；XML 文件名、sku、端点与本机扬声器一致 ✓
- 无其他机型数据混入：转换输入只使用上述单个 XML 文件。

## 5. Gate B 结论

**PASS（DAX3）。** 可追溯的本机匹配参数已取得：DAX3 XML + INF 绑定链完整，可进入阶段 C。

转换输入（TUNING）绝对路径：

```
~/work/x13-audio-port/driver/extracted/code$GetExtractPath$/Dolby/ext_thinkpad_AIO_rtk_19h1_20h1_v6.108.104.39/DEV_0257_SUBSYS_17AA22AF_PCI_SUBSYS_22AF17AA.xml
```

建议 profile：`music`（原厂正常/平衡或音乐模式；变体默认 `balanced`）。最终以阶段 C `--list` 输出为准。
