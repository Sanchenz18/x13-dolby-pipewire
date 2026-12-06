# ThinkPad X13 Gen 1 — 把原厂 Dolby 扬声器调音用到 PipeWire 上

[English](README.md)

把 ThinkPad X13 Gen 1（Intel 版）内置扬声器的**原厂 Dolby 调音**移植到
Linux：从联想官方 Windows 驱动里取出调音参数，用开源转换器
[speaker-tuning-to-easyeffects](https://github.com/antoinecellerier/speaker-tuning-to-easyeffects)
转换，再以用户级 **PipeWire 滤镜链**的形式部署，全程只作用于内置扬声器 sink。

> **这是什么、不是什么**
> - 这是原厂逐机型扬声器调音数据的转换使用，**不是**官方 Dolby APO，
>   没有 Dolby Atmos / Dolby Audio 认证，也不启用任何 Dolby 私有解码或渲染。
> - 联想驱动包与 Dolby 调音数据**不在本仓库内**（版权归联想与 Dolby），
>   需要你自己从联想官网下载驱动；安装脚本会用 SHA256 校验。

## 已验证的参考机型

| 项目 | 值 |
|---|---|
| 机型 | ThinkPad X13 Gen 1，Intel 版（机型 20T2 / 20T3） |
| Codec | Realtek ALC257（0x10ec0257），子系统 Lenovo 17aa:22af |
| 驱动 | 联想 DS544157，Realtek Audio 6.0.9045.1（`n2ya116w.exe`） |
| 调音 | DAX3 XML，tuning_version 10，端点 `internal_speaker`，48 kHz 立体声 |
| 转换器 | speaker-tuning-to-easyeffects **v2026.11.1**（固定版本） |
| Profile | `music`（Balanced 变体） |
| 链路 | 卷积器（双声道 IR）→ LSP 多段压缩（8 段）→ LSP 限幅器（约 −1 dB） |

完整的匹配证据链（驱动、INF 绑定、调音 XML 如何与实测硬件 ID 对上）在
[docs/driver-match.md](docs/driver-match.md)；转换实测结果与验收清单在
[docs/implementation-report.md](docs/implementation-report.md)。

## 依赖

- Arch Linux + PipeWire + WirePlumber（脚本用 `pacman` 装包；其他发行版请自行替换该步）
- 软件包：`python-numpy python-scipy lsp-plugins-lv2 lilv-tools`
  （安装脚本会逐项检查并询问是否安装——这是全脚本唯一用 sudo 的步骤）

## 用法

```bash
git clone https://github.com/Sanchenz18/x13-dolby-pipewire.git
cd x13-dolby-pipewire
scripts/install.sh            # 交互式，每个关键步骤都会询问
scripts/install.sh --dry-run  # 只读演练，不改系统
scripts/install.sh --yes      # 全部按推荐默认回答
```

流程：预检 → 依赖 → 驱动下载与 SHA256 校验 → 解包与硬件匹配（Gate B）→
固定版本上游转换器 → 离线 staging 转换与校验 → 备份现有音频配置 → 部署 →
重启音频服务（会短暂断声，先询问）→ 自动化验证 → 手动测试提示（耳机插拔、
听音 A/B、15 分钟稳定性）。脚本幂等可重跑，已完成的步骤会跳过。
界面语言按系统语言自动切换（`zh*` 显示中文，其他显示英文）。

随时回滚：

```bash
scripts/rollback.sh   # 按清单精确回滚：只处理本次部署动过的文件
```

## 安全特性

- 只动用户级配置；不重启整机，不动内核、BIOS、ALSA quirk 与固件。
- 滤镜只作用于内置扬声器——耳机走独立 profile/sink，不受滤镜处理
  （路由已实测确认；脚本仍会让你插拔耳机亲耳确认）。
- 任何一步失败即停，打印原因与下一步建议；离线 staging 校验通过前不部署。
- 回滚精确：新增文件哈希与部署清单一致才删除，被覆盖的文件从备份恢复，
  有冲突先报告、绝不覆盖。

## 换其他机型

机器相关参数（驱动地址/SHA256、调音 XML 名/SHA256、上游固定提交、
profile、目标 sink）都集中在 `scripts/install.sh` 顶部的 `CONFIG` 区。
换机型必须重做匹配（Gate B）：找你机型对应的官方驱动，核对
codec ID + 子系统 ID → INF 绑定 → 调音 XML 这条链后再转换，
不要拿其他机型的调音文件凑数。

## 致谢与许可

- 转换器：[speaker-tuning-to-easyeffects](https://github.com/antoinecellerier/speaker-tuning-to-easyeffects)
  （作者 Antoine Cellerier）——本项目只是固定版本并调用它，转换的功劳归上游。
- 本仓库的脚本与文档以 [MIT 许可证](LICENSE) 发布。MIT 许可**不覆盖**
  联想驱动包与 Dolby 调音数据，它们不在本仓库内分发。
