# 实施报告 — X13 Gen 1 Dolby 调音参数移植到 PipeWire

**参考机型：** ThinkPad X13 Gen 1（Intel，DMI 20T3）｜**系统：** Arch Linux / PipeWire
**状态（2026-12-06）：** Gate A/B/C 全部通过；脚本已就绪并通过 dry-run 演练；
首次正式运行在步骤 5 撞到脚本的文件名前缀 bug（见 §6），已修复，待重新运行部署。

> 本报告只记录实测结果。未做的验收标 PENDING，不伪造听音结论。

## 0. 阶段 A：环境实测（Gate A 通过）

- DMI：20T3（ThinkPad X13 Gen 1，Intel 版）
- PCI 音频：8086:02c8，子系统 Lenovo 17aa:22af，驱动 `sof-audio-pci-intel-cnl`
- Codec 实测：**Realtek ALC257**（Vendor 0x10ec0257，Subsystem 0x17aa22af）——联想 PSREF 写的 ALC3287 与实测不符，匹配以实测为准
- PipeWire 1.6.12、WirePlumber 0.5.19、sof-firmware 已装，三个音频服务全部 active
- 默认扬声器 sink：`alsa_output.pci-0000_00_1f.3-platform-skl_hda_dsp_generic.HiFi__Speaker__sink`
- 路由实测：扬声器 sink 只有 `[Out] Speaker` 一个端口；耳机是另一条 HiFi profile、独立 sink，插耳机时切换 profile。因此不需要 speaker port hook，耳机隔离靠 profile 切换（E05 仍需实测插拔确认）
- 基线音频图已存档（pw-dump）

## 1. 阶段 B：原厂驱动获取与匹配（Gate B 通过，DAX3）

完整证据链见 [driver-match.md](driver-match.md)。要点：

- 驱动包：联想 DS544157，Realtek Audio 6.0.9045.1，`n2ya116w.exe`（129,633,104 字节，SHA256 `cd6c8b8…d42`），官方直链下载
- 解包：innoextract 1.9（7z 解不开 Inno Setup 6 的 zlb 流），共 1039 个文件；仅解包，未运行任何安装程序
- 调音文件：`DEV_0257_SUBSYS_17AA22AF_PCI_SUBSYS_22AF17AA.xml`（51,510 字节，SHA256 `c75e72f…216`；tuning_version 10；端点 internal_speaker，48000 Hz，2 声道；profiles：dynamic、game、movie、music、off、voice 等）
- INF 绑定：`dax3_ext_rtk.inf` 第 97/98 行绑定 `HDAUDIO/INTELAUDIO …VEN_10EC&DEV_0257&SUBSYS_17AA22AF`，第 380/466 行引用同名 XML；安装节名与 XML 的 sku（DolbyAudioSpeakerSystem）一致
- 较新候选驱动（6.0.9354.1）包内的同名 XML 与本包逐字节相同，即新驱动未更新本机调音参数，故以 DS544157 为准

## 2. 阶段 C：离线转换（Gate C 通过）

- 上游工具：speaker-tuning-to-easyeffects，固定 tag **v2026.11.1**（commit `f37f847…`）
- 输入：Gate B 的 DAX3 XML；profile `music`（Balanced 变体）；prefix `X13-OEM`
- 生成：`X13_OEM_Music_Balanced.conf` + `X13_OEM_Music_Balanced.irs`（RIFF WAVE，IEEE Float，立体声，48000 Hz，32,826 字节；两次独立生成结果一致）
- 链路：双声道 convolver（IR）→ LSP 多段压缩 `mb_compressor_stereo`（8 段）→ LSP 限幅器 `limiter_stereo`（约 −1 dB）
- 扬声器校正：−2.7 dB（1313 Hz）到 +8.3 dB（11250 Hz），左右声道分别校正；ieq-amount 10%；regulator 9/20 频段有限制（最深 −40 dB）并补了耦合频段上限；volmax-boost +6.0 dB；autogain 默认关（上游 issue #25 的取舍）
- 校正检查：3 个滤镜与调音曲线吻合在 0.02 dB 内
- 链内只有 LSP 插件，**calf 不被引用**；lv2 校验在装好 lilv-tools 后于正式运行时补做

## 3. 部署设计（阶段 D）

- 部署物只有用户级 PipeWire filter-chain 配置（`~/.config/pipewire/pipewire.conf.d/` 下的 conf + irs），耳机 profile/sink 不经过该链
- 部署前自动备份 `~/.config/pipewire`、`~/.config/wireplumber`、`~/.local/share/wireplumber/scripts` 并生成回滚清单（manifest：每个文件的 SHA256 + 类型 + 备份路径）
- 回滚（scripts/rollback.sh）：按清单精确处理——新增文件哈希匹配才删、被覆盖文件从备份恢复、冲突先报告不覆盖；绝不整目录删除
- 重启音频服务会短暂断声，脚本在该步前明确询问

## 4. 验收 E01–E09

| 验收项 | 状态 | 说明 |
|---|---|---|
| E01 参数真实性 | PASS | Gate B 通过，证据链完整、哈希可复核 |
| E02 转换可重现 | PASS | 同一 XML + 固定版本两次生成一致（.irs 字节数一致） |
| E03 图与服务 | PENDING | 部署后验证（滤镜节点 effect_input/effect_output 出现在音频图中） |
| E04 音频安全 | PENDING | 部署后低音量测试 |
| E05 输出隔离 | PENDING | 路由结构已确认，插拔实测待部署后由用户做 |
| E06 稳定性 | PENDING | 15 分钟播放，用户手动 |
| E07 持久性 | PENDING | 注销/重启后复查 |
| E08 回滚 | PENDING | rollback.sh 已写并通过语法检查，实际回滚待部署后测 |
| E09 听感 | PENDING | 用户 A/B 听音，脚本不代劳 |

## 5. 依赖

```bash
sudo pacman -S --needed python-numpy python-scipy lsp-plugins-lv2 lilv-tools
# 可选：innoextract（项目可自带 standalone 版备用）
```

install.sh 会在步骤 1 逐项检查并询问安装（全脚本唯一用 sudo 的步骤）。不要做部分升级。

## 6. 脚本演练与修复记录

- dry-run 演练（正式运行前）：全程退出码 0，部署/重启/验证在演练模式下正确跳过
- 演练发现并修复的问题：
  1. 多处 `[ ]` 测试少空格（含 `[!` 与 `!=` 写法），`bash -n` 查不出来，靠实际演练暴露
  2. dry-run 模式未跳过备份/验证/手动确认三步，已加守卫
- 首次正式运行（2026-12-06）在步骤 5 失败：脚本里写死的文件名前缀用了连字符（`X13-OEM`），而转换器实际生成的是下划线文件名（`X13_OEM_…`），且转换器拒绝覆盖已存在文件。已修复：文件名前缀与转换器参数分离，重做前先删除旧文件。**失败时尚未部署任何文件，系统音频未受影响。**
- 发布整理时另修一处同类隐患：步骤 3 重解包路径上的一个 `!=` 比较少空格（此前一直走的是"XML 已存在"早退路径，未被触发）
- 发布版脚本另加：按系统语言的中英双语界面、目标 sink 自动检测、机器参数集中到脚本顶部 CONFIG 区
