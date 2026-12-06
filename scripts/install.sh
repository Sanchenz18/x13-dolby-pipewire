#!/usr/bin/env bash
# install.sh — Port the ThinkPad X13 Gen 1 OEM Dolby tuning to PipeWire:
#              interactive one-shot installer (idempotent, safe to re-run).
#              界面语言按系统语言自动切换（zh* → 中文，其他 → English）。
#
# Run as your normal user (NOT root / sudo). Only the package-install step
# calls sudo; everything else runs unprivileged. Never reboots the machine,
# never touches kernel / BIOS / ALSA quirks / firmware.
# 以普通用户身份运行（不要用 root / sudo 运行本脚本）。只有“安装系统包”一步会
# 调用 sudo。不重启整机，不动内核 / BIOS / ALSA quirk / 固件。
#
# Usage / 用法:
#   scripts/install.sh [--dry-run] [--yes]
#   --dry-run  read-only rehearsal: prints what each step would do
#   --yes      answer every prompt with the recommended default
# Log: evidence/install-<datetime>.log; progress: .install-state
#
# Flow / 流程: preflight → deps → driver → unpack+match (Gate B) → upstream
# → staging conversion → backup → deploy → restart audio services (brief
# mute, asks first) → verify → manual test prompts. Any failure stops at
# that step with a reason and a suggested next action.
set -u

WORK="$(cd "$(dirname "$0")/.." && pwd)"
cd "$WORK" || exit 2

# ================================================================
# CONFIG — machine-specific values (verified for the reference machine:
# ThinkPad X13 Gen 1 Intel 20T2/20T3, Realtek ALC257, subsystem 17aa:22af).
# 机器相关参数集中在这里。换机型/驱动版本时改这一段，并重新走 Gate B/C 验证。
# ================================================================
DRIVER_URL="https://download.lenovo.com/pccbbs/mobiles/n2ya116w.exe"
DRIVER_FILE="n2ya116w.exe"
DRIVER_SHA256="cd6c8b856facf036ef46b7fb7bcace3d7b2a7c8088ce2624fb125180d9ff8d42"
TUNING="$WORK/driver/extracted/code\$GetExtractPath\$/Dolby/ext_thinkpad_AIO_rtk_19h1_20h1_v6.108.104.39/DEV_0257_SUBSYS_17AA22AF_PCI_SUBSYS_22AF17AA.xml"
XML_SHA256="c75e72f358ddaf16751c4af186ae5d6e6f0184678557aba2f3641228974e8216"
UPSTREAM_DIR="$WORK/upstream/speaker-tuning-to-easyeffects"
UPSTREAM_COMMIT="f37f847d2f3e9e7dcb52448e7199e2523627ead4" # tag v2026.11.1
UPSTREAM_URL="https://github.com/antoinecellerier/speaker-tuning-to-easyeffects"
PROFILE="music"
PREFIX="X13-OEM"
# Target speaker sink. Empty = auto-detect in preflight (default sink if it is
# a Speaker sink, else the first *Speaker* sink); FALLBACK_SINK is used when
# detection finds nothing. 目标扬声器 sink：留空自动检测，检测不到用兜底值。
SINK=""
FALLBACK_SINK="alsa_output.pci-0000_00_1f.3-platform-skl_hda_dsp_generic.HiFi__Speaker__sink"
FILE_PREFIX="X13_OEM" # 转换器写文件时把 PREFIX 里的 - 换成 _，文件名以这个为准
CONF_NAME="${FILE_PREFIX}_Music_Balanced.conf"
IRS_NAME="${FILE_PREFIX}_Music_Balanced.irs"
# 系统包（Arch）：python-numpy / python-scipy 供转换；lsp-plugins-lv2 供滤镜链运行；
# lilv-tools（lv2info）供校验；innoextract 供解包（已有 standalone 备用，可不装系统版）
DEPS_PKGS="python-numpy python-scipy lsp-plugins-lv2 lilv-tools"
DEPS_OPTIONAL="innoextract calf"
VENV="$WORK/.venv"

# ---- 界面语言 / UI language (LC_ALL > LANG; zh* → 中文, otherwise English) ----
UI_LANG=en
case "${LC_ALL:-${LANG:-}}" in zh*|ZH*) UI_LANG=zh ;; esac
export UI_LANG
declare -A MSG_EN=()
# T "中文模板 %s" [args...] — en 模式查目录翻译后按模板格式化；zh 模式原样格式化。
# T "Chinese template %s" [args...] — translate (en) + printf-format.
T() { local fmt="$1"; shift; local out="$fmt"
  if [ "$UI_LANG" = en ]; then out="${MSG_EN[$fmt]:-$fmt}"; fi
  if [ $# -gt 0 ]; then printf "$out" "$@"; else printf '%s' "$out"; fi }

LOG="$WORK/evidence/install-$(date +%Y%m%d-%H%M%S).log"
STATE="$WORK/.install-state"
DRY_RUN=0
ASSUME_YES=0

for a in "$@"; do
case "$a" in
--dry-run) DRY_RUN=1;;
--yes) ASSUME_YES=1;;
-h|--help)
sed -n '2,20p' "$0"
exit 0;;
*) echo "未知参数 / Unknown argument: $a (--dry-run / --yes)" >&2; exit 2;;
esac
done

mkdir -p "$WORK/evidence" "$WORK/staging/pw" "$WORK/staging/wp-scripts" "$WORK/staging/wp-conf" "$WORK/backup"
touch "$STATE"

# ---- 消息目录 / message catalog (zh template -> English) ----
MSG_EN+=(
["请不要用 root 运行本脚本（转换器会拒绝，且生成的文件属主会错）。"]="Do not run this script as root (the converter refuses, and generated files would get the wrong owner)."
["以普通用户运行：cd 到项目目录后执行 scripts/install.sh"]="Run as your normal user: cd to the project directory and run scripts/install.sh"
["当前用户：%s（非 root）"]="Current user: %s (non-root)"
["工作目录不完整：%s 不存在。"]="Working directory incomplete: %s does not exist."
["确认在项目目录下运行（scripts 的上级目录应含 driver/ 子目录）。"]="Run from the project directory (the parent of scripts/ must contain a driver/ subdirectory)."
["PipeWire 与 WirePlumber 正在运行"]="PipeWire and WirePlumber are running"
["PipeWire 或 WirePlumber 未运行。"]="PipeWire or WirePlumber is not running."
["先确认基础音频正常：systemctl --user status pipewire wireplumber"]="First make sure basic audio works: systemctl --user status pipewire wireplumber"
["已保存部署前音频图：evidence/pw-before-install.json"]="Saved pre-install audio graph: evidence/pw-before-install.json"
["警告：pw-dump 保存失败，继续（不阻塞）"]="Warning: pw-dump save failed, continuing (non-blocking)"
["部署前音频图已存在"]="Pre-install audio graph already exists"
["目标 sink（自动检测）：%s"]="Target sink (auto-detected): %s"
["目标 sink（检测未果，使用兜底值）：%s"]="Target sink (detection failed, using fallback): %s"
["== 步骤 0：预检 =="]="== Step 0: preflight =="
["== 步骤 1：依赖检查与安装 =="]="== Step 1: dependencies =="
["已安装：%s %s"]="Installed: %s %s"
["缺失：%s"]="Missing: %s"
["已安装（可选）：%s"]="Installed (optional): %s"
["未安装（可选，可跳过）：%s —— innoextract 已有 standalone 备用（driver/tools）；calf 不被本次滤镜链引用"]="Not installed (optional, skippable): %s — a standalone innoextract is bundled (driver/tools); calf is not used by this filter chain"
["系统包齐全，无需安装"]="All required packages present, nothing to install"
["缺失的必需包：%s"]="Missing required packages:%s"
["说明：转换需要 python-numpy / python-scipy；滤镜链运行需要 lsp-plugins-lv2；校验需要 lilv-tools（lv2info）。"]="Note: conversion needs python-numpy / python-scipy; the filter chain needs lsp-plugins-lv2 at runtime; validation needs lilv-tools (lv2info)."
["DRY-RUN：会询问是否执行 sudo pacman -S --needed%s"]="DRY-RUN: would ask to run sudo pacman -S --needed%s"
["是否现在安装缺失的包（sudo pacman -S --needed%s，需输入密码；不做系统升级）？"]="Install the missing packages now (sudo pacman -S --needed%s, password required; no system upgrade)?"
["依赖安装完成"]="Dependencies installed"
["pacman 安装失败。"]="pacman install failed."
["检查网络/仓库后手动执行：sudo pacman -S --needed%s；不要做部分升级，若仓库数据库需更新请做完整系统升级后再跑本脚本。"]="Check network/repos, then run manually: sudo pacman -S --needed%s. No partial upgrades: if the repo database needs a refresh, do a full system upgrade first, then re-run this script."
["用户跳过系统包安装；检测到项目 venv 已有 numpy/scipy，转换可继续，但部署后滤镜链需要 lsp-plugins-lv2 才能加载。"]="User skipped package install; the project venv has numpy/scipy so conversion can continue, but the deployed filter chain needs lsp-plugins-lv2 to load."
["警告：未安装 lsp-plugins-lv2 时，重启后滤镜 sink 不会出现；验证步骤会报 FAIL，届时再安装也不迟。"]="Warning: without lsp-plugins-lv2 the filter sink will not appear after restart and verification will FAIL; it can still be installed then."
["用户跳过安装，且无可用的 numpy/scipy（系统包与 venv 均无），转换无法进行。"]="User skipped install and no numpy/scipy is available (neither system packages nor venv); conversion cannot proceed."
["任选其一：1）重新运行本脚本并在该步选 y；2）手动执行 sudo pacman -S --needed%s 后再跑本脚本。"]="Either: 1) re-run this script and answer y at that step; or 2) run sudo pacman -S --needed%s manually, then re-run this script."
["== 步骤 2：驱动包 =="]="== Step 2: driver package =="
["驱动包已存在且 SHA256 匹配：%s（Realtek Audio 6.0.9045.1，DS544157）"]="Driver package present and SHA256 matches: %s (Realtek Audio 6.0.9045.1, DS544157)"
["警告：%s 存在但哈希不符（可能下载不完整），将重新下载。"]="Warning: %s exists but its hash does not match (possibly an incomplete download); downloading again."
["官方地址：%s"]="Official URL: %s"
["期望 SHA256：%s"]="Expected SHA256: %s"
["DRY-RUN：会询问是否现在下载（curl -C - 断点续传）"]="DRY-RUN: would ask to download now (curl -C - resume)"
["是否现在下载驱动包（约 124MB，curl -C - 断点续传，失败可重跑本脚本续传）？"]="Download the driver package now (about 124 MB, resumable with curl -C -; re-running this script resumes)?"
["直连下载完成"]="Direct download finished"
["经本地代理下载完成"]="Download via local proxy finished"
["两次下载都失败（直连与本地代理 10808）。"]="Both downloads failed (direct and via local proxy 10808)."
["检查本机网络/代理后重跑本脚本（curl -C - 会断点续传，不用从头下载）。"]="Check this machine's network/proxy, then re-run this script (curl -C - resumes; no need to start over)."
["下载完成，SHA256 校验通过"]="Download finished, SHA256 verified"
["文件已下载但 SHA256 不符（期望 %s，实际 %s）。"]="Downloaded file's SHA256 does not match (expected %s, got %s)."
["删除 %s 后重跑本脚本重新下载；若反复不符，检查代理是否篡改下载内容。"]="Delete %s and re-run this script to download again; if it keeps mismatching, check whether a proxy is tampering with the download."
["用户跳过下载，且本地无校验通过的驱动包。"]="User skipped the download and no verified driver package is present."
["手动把 n2ya116w.exe 放到 %s 后重跑本脚本（脚本会校验 SHA256）。"]="Place n2ya116w.exe into %s manually, then re-run this script (it verifies the SHA256)."
["== 步骤 3：解包与匹配（Gate B）=="]="== Step 3: unpack and match (Gate B) =="
["调音 XML 已解包且 SHA256 匹配：DEV_0257_SUBSYS_17AA22AF_PCI_SUBSYS_22AF17AA.xml"]="Tuning XML unpacked and SHA256 matches: DEV_0257_SUBSYS_17AA22AF_PCI_SUBSYS_22AF17AA.xml"
["driver-match.md 已存在"]="driver-match.md already exists"
["使用项目自带的 innoextract 1.9（driver/tools）"]="Using the bundled innoextract 1.9 (driver/tools)"
["找不到 innoextract（7z 解不开 Inno Setup 6 的 zlb 流）。"]="innoextract not found (7z cannot open Inno Setup 6 zlb streams)."
["安装系统版：sudo pacman -S innoextract 后重跑本脚本。"]="Install the system package: sudo pacman -S innoextract, then re-run this script."
["DRY-RUN：会用 %s 解包到 driver/extracted 并核对 XML 哈希与 INF 绑定行"]="DRY-RUN: would unpack with %s into driver/extracted and verify the XML hash and INF binding lines"
["正在解包（约 1 分钟）……"]="Unpacking (about 1 minute)..."
["解包完成（日志：evidence/unpack.log）"]="Unpack finished (log: evidence/unpack.log)"
["innoextract 失败，见 evidence/unpack.log。"]="innoextract failed; see evidence/unpack.log."
["检查磁盘空间后重跑本脚本（解包可重复执行）。"]="Check disk space, then re-run this script (unpacking is repeatable)."
["解包后找不到本机调音 XML：%s"]="Tuning XML for this machine not found after unpacking: %s"
["Gate B 判 BLOCKED：不要用其他机型文件凑数。保留 evidence/unpack.log 供复查。"]="Gate B BLOCKED: do not substitute another model's files. Keep evidence/unpack.log for review."
["XML 哈希与预期不符（期望 %s，实际 %s）。"]="XML hash does not match (expected %s, got %s)."
["Gate B 存疑：停下复查，不要继续。"]="Gate B in doubt: stop and review; do not continue."
["INF 绑定核对通过：HDAUDIO/INTELAUDIO DEV_0257 SUBSYS_17AA22AF + XML 引用行均在 dax3_ext_rtk.inf"]="INF binding verified: HDAUDIO/INTELAUDIO DEV_0257 SUBSYS_17AA22AF and the XML reference lines are all in dax3_ext_rtk.inf"
["INF 里找不到本机 codec/子系统的绑定行。"]="No binding lines for this machine's codec/subsystem found in the INF."
["Gate B 通过（DAX3）：DEV_0257_SUBSYS_17AA22AF，tuning_version 10，端点 internal_speaker"]="Gate B passed (DAX3): DEV_0257_SUBSYS_17AA22AF, tuning_version 10, endpoint internal_speaker"
)
MSG_EN+=(
["== 步骤 4：上游工具（固定版本）=="]="== Step 4: upstream tool (pinned version) =="
["上游已在固定版本：tag v2026.11.1（%s）"]="Upstream already at the pinned version: tag v2026.11.1 (%s)"
["上游已存在但版本不是固定提交（当前 %s），将切换到 v2026.11.1。"]="Upstream exists but is not at the pinned commit (now %s); switching to v2026.11.1."
["DRY-RUN：会 clone（或 checkout）上游到 tag v2026.11.1（%s）"]="DRY-RUN: would clone (or check out) upstream at tag v2026.11.1 (%s)"
["直连 clone 失败，改走本地代理 10808 重试……"]="Direct clone failed; retrying via local proxy 10808..."
["git clone 失败（直连与代理均失败）。"]="git clone failed (both direct and via proxy)."
["检查本机网络/代理后重跑本脚本。"]="Check this machine's network/proxy, then re-run this script."
["checkout v2026.11.1 失败。"]="checkout of v2026.11.1 failed."
["检查上游目录状态后重跑本脚本。"]="Check the upstream directory state, then re-run this script."
["上游固定完成：%s"]="Upstream pinned: %s"
["checkout 后提交号不符（期望 %s，实际 %s）。"]="Commit after checkout does not match (expected %s, got %s)."
["不要用未验证的版本继续。"]="Do not continue with an unverified version."
["转换用 Python：%s（numpy 可用）"]="Python for conversion: %s (numpy available)"
["没有可用的 numpy（系统 python3 与 venv 均无）。"]="No usable numpy (neither system python3 nor the venv)."
["回到步骤 1 安装 python-numpy/python-scipy，或建 venv 装 numpy/scipy 后重跑本脚本。"]="Go back to step 1 and install python-numpy/python-scipy, or create a venv with numpy/scipy, then re-run this script."
["== 步骤 5：离线试转换（staging）=="]="== Step 5: offline trial conversion (staging) =="
["回到步骤 1 安装 python-numpy/python-scipy 后重跑本脚本。"]="Go back to step 1, install python-numpy/python-scipy, then re-run this script."
["staging 已有生成好的 %s，是否跳过重新生成（选否会重做）？"]="Staging already contains a generated %s. Skip regenerating (answer no to redo)?"
["staging 已存在，复用"]="Staging already exists; reusing"
["列出端点与 profile（--list）："]="Listing endpoints and profiles (--list):"
["--list 失败。"]="--list failed."
["检查 TUNING 路径与上游版本。"]="Check the TUNING path and the upstream version."
["试运行（--dry-run，不写系统）："]="Trial run (--dry-run, writes nothing):"
["--dry-run 失败。"]="--dry-run failed."
["看上面输出定位（常见于 numpy 缺失或 XML 不支持）。"]="See the output above (common causes: missing numpy or an unsupported XML)."
["DRY-RUN：会用 --no-activate 生成 staging（不重启、不部署）"]="DRY-RUN: would generate staging with --no-activate (no restart, no deploy)"
["生成 staging（--no-activate）："]="Generating staging (--no-activate):"
["staging 生成失败。"]="Staging generation failed."
["看上面输出；不要跳过校验直接部署。"]="See the output above; do not deploy without validation."
["staging 缺少 %s。"]="Staging is missing %s."
["检查转换输出。"]="Check the converter output."
["IR：48000 Hz 立体声（%s）"]="IR: 48000 Hz stereo (%s)"
["IR 采样率异常：%s"]="Unexpected IR sample rate: %s"
["停下复查，不要部署。"]="Stop and review; do not deploy."
["停下复查。"]="Stop and review."
["插件 URI：LSP 多段压缩 + LSP 限幅器（保护滤镜在链内）"]="Plugin URIs: LSP multiband compressor + LSP limiter (protection filters in chain)"
["conf 里找不到预期的 LSP 插件 URI。"]="Expected LSP plugin URIs not found in the conf."
["检查转换输出是否用了别的插件。"]="Check whether the converter output used different plugins."
["目标 sink：%s"]="Target sink: %s"
["conf 里目标 sink 不是本机扬声器 sink。"]="The conf's target sink is not this machine's speaker sink."
["注意：staging 生成了扬声器端口 hook（wp-scripts 非空）。本机扬声器 sink 只有一个 Speaker 端口，预期是不装 hook；请核对 hook 内容后再继续。"]="Note: staging generated a speaker-port hook (wp-scripts is not empty). This machine's speaker sink has a single Speaker port, so no hook is expected; review the hook content before continuing."
["无端口 hook（符合预期：扬声器 sink 只有一个 Speaker 端口，耳机走独立 profile/sink）"]="No port hook (as expected: the speaker sink has a single Speaker port; headphones use a separate profile/sink)"
["staging 生成并校验通过：%s + %s"]="Staging generated and validated: %s + %s"
["== 步骤 6：备份现有配置 =="]="== Step 6: back up existing config =="
["dry-run：跳过实际备份（正式运行时会备份 ~/.config/pipewire、~/.config/wireplumber、~/.local/share/wireplumber/scripts 并生成清单）"]="dry-run: skipping the actual backup (a real run backs up ~/.config/pipewire, ~/.config/wireplumber, ~/.local/share/wireplumber/scripts and writes an inventory)"
["已有备份记录（backup/backup-info-*.txt），复用最近一份"]="A backup record already exists (backup/backup-info-*.txt); reusing the latest"
["复制 %s 失败。"]="Copying %s failed."
["检查磁盘空间后重跑本脚本。"]="Check disk space, then re-run this script."
["备份完成：%s（清单：backup/backup-info-%s.txt）"]="Backup done: %s (inventory: backup/backup-info-%s.txt)"
["== 步骤 7：部署到正式目录 =="]="== Step 7: deploy to the real config dirs =="
["正式目录已有 %s，是否跳过重新部署（选否会重做）？"]="The target dir already contains %s. Skip redeploying (answer no to redo)?"
["正式目录已有部署文件，复用"]="Deployed files already present; reusing"
["将部署：%s + %s（另有 WirePlumber hook 文件时一并部署）"]="Will deploy: %s + %s (plus any WirePlumber hook files)"
["注意：本次只写 PipeWire/WirePlumber 的用户配置目录，不动其他配置。"]="Note: this only writes to the PipeWire/WirePlumber user config dirs; nothing else is touched."
["DRY-RUN：会用与 staging 相同的命令重新生成到正式目录（--no-activate，不重启）"]="DRY-RUN: would regenerate into the real dirs with the same command as staging (--no-activate, no restart)"
["是否部署到正式目录？"]="Deploy to the real config dirs?"
["用户取消部署。"]="User cancelled the deployment."
["随时重跑本脚本继续（已完成的步骤会跳过）。"]="Re-run this script any time to continue (finished steps are skipped)."
["没有可用的 numpy。"]="No usable numpy."
["回到步骤 1 安装依赖后重跑本脚本。"]="Go back to step 1, install the dependencies, then re-run this script."
["生成正式配置失败。"]="Generating the real config failed."
["看上面输出；staging 仍在，可先检查 staging 输出。"]="See the output above; staging is still there, check its output first."
["正式目录缺少生成的文件。"]="Generated files are missing in the target dir."
["检查 %s。"]="Check %s."
["正式 conf 与 staging 一致（仅 .irs 路径不同）"]="Deployed conf matches staging (only the .irs path differs)"
["警告：正式 conf 与 staging 有超出路径的差异，请核对：diff staging/pw/%s %s"]="Warning: deployed conf differs from staging beyond paths; review: diff staging/pw/%s %s"
["差异如上，是否继续（选否则停下人工核对）？"]="Differences as shown above. Continue (answer no to stop and review manually)?"
["用户因差异取消。"]="User cancelled because of the differences."
["核对差异后重跑本脚本。"]="Review the differences, then re-run this script."
["部署完成；回滚清单：%s"]="Deployment done; rollback manifest: %s"
)
MSG_EN+=(
["步骤失败：%s"]="Step failed: %s"
["下一步建议：%s"]="Next step: %s"
["完整日志：%s"]="Full log: %s"
["DRY-RUN 提问（假设回答：%s）：%s"]="DRY-RUN prompt (assuming answer: %s): %s"
["提问（--yes，按默认 %s）：%s"]="Prompt (--yes, using default %s): %s"
["未知参数：%s（可用 --dry-run / --yes）"]="Unknown argument: %s (available: --dry-run / --yes)"
["== 步骤 8：重启音频服务 =="]="== Step 8: restart audio services =="
["警告：这一步会重启 pipewire / pipewire-pulse / wireplumber，音频会短暂中断（约数秒），正在播放的内容会停一下。"]="Warning: this restarts pipewire / pipewire-pulse / wireplumber; audio will cut out briefly (a few seconds) and anything playing will pause."
["DRY-RUN：会询问是否重启音频服务"]="DRY-RUN: would ask to restart the audio services"
["是否现在重启音频服务？"]="Restart the audio services now?"
["用户取消重启（未部署的滤镜不会生效）。"]="User cancelled the restart (the deployed filter will not take effect)."
["可稍后手动重启：systemctl --user restart pipewire.service pipewire-pulse.service wireplumber.service；或重跑本脚本。"]="You can restart manually later: systemctl --user restart pipewire.service pipewire-pulse.service wireplumber.service; or re-run this script."
["音频服务重启命令已发出"]="Audio service restart issued"
["systemctl --user restart 失败。"]="systemctl --user restart failed."
["检查：systemctl --user status pipewire wireplumber；失败时可运行 scripts/rollback.sh 回滚。"]="Check: systemctl --user status pipewire wireplumber; on failure you can roll back with scripts/rollback.sh."
["三个服务均为 active"]="All three services are active"
["重启后有服务不是 active。"]="Some service is not active after the restart."
["检查 journal：journalctl --user -u pipewire -u wireplumber -b；必要时运行 scripts/rollback.sh 回滚。"]="Check the journal: journalctl --user -u pipewire -u wireplumber -b; roll back with scripts/rollback.sh if needed."
["== 步骤 9：自动化验证 =="]="== Step 9: automated verification =="
["dry-run：跳过自动化验证（未部署，音频图中不会有滤镜节点，验证留待正式运行）"]="dry-run: skipping automated verification (nothing deployed, so no filter nodes in the audio graph; verification happens on a real run)"
["--- doctor ---"]="--- doctor ---"
["警告：--doctor 返回非零（见上文），继续其他检查。"]="Warning: --doctor returned non-zero (see above); continuing with other checks."
["--- 服务与输出设备 ---"]="--- services and output devices ---"
["扬声器 sink 存在"]="Speaker sink present"
["扬声器 sink 不见了。"]="The speaker sink is gone."
["运行 scripts/rollback.sh 回滚后检查。"]="Roll back with scripts/rollback.sh, then investigate."
["--- 保存部署后音频图 ---"]="--- saving post-deploy audio graph ---"
["已保存 evidence/pw-after.json"]="Saved evidence/pw-after.json"
["pw-dump 失败。"]="pw-dump failed."
["检查 PipeWire 是否正常运行。"]="Check whether PipeWire is running properly."
["--- 滤镜节点与链路 ---"]="--- filter nodes and links ---"
["滤镜节点已加载（effect_input/effect_output 均存在）"]="Filter nodes loaded (both effect_input and effect_output present)"
["滤镜节点未出现在音频图中（sink 未加载滤镜链）。"]="Filter nodes do not appear in the audio graph (the sink did not load the filter chain)."
["常见原因：lsp-plugins-lv2 未安装。安装后重启服务：sudo pacman -S lsp-plugins-lv2，然后 systemctl --user restart pipewire wireplumber；或运行 scripts/rollback.sh 回滚。"]="Common cause: lsp-plugins-lv2 is not installed. Install it and restart the services: sudo pacman -S lsp-plugins-lv2, then systemctl --user restart pipewire wireplumber; or roll back with scripts/rollback.sh."
["--- 播放流是否经过滤镜（需配合播放）---"]="--- does the playback stream pass through the filter (needs playback) ---"
["请现在播放一段音频（音乐/语音均可，保持播放），然后按回车。"]="Play some audio now (music or speech, keep it playing), then press Enter."
["播放中？按回车继续检查…… "]="Playing? Press Enter to check... "
["--- journal 错误检查（重启后至今）---"]="--- journal error check (since the restart) ---"
["journal 无新增 error/failed（近 10 分钟）"]="No new error/failed lines in the journal (last 10 minutes)"
["上面是 journal 里的 error/failed 行，请人工判断是否与本次滤镜有关；无关可继续。"]="The lines above are error/failed entries from the journal; judge manually whether they relate to this filter. If unrelated, you can continue."
["自动化验证完成"]="Automated verification complete"
["== 步骤 10：手动测试提示（以下由用户本人确认，脚本不代劳）=="]="== Step 10: manual tests (confirmed by you personally; the script cannot do these) =="
["dry-run：跳过手动测试确认（正式运行时会逐项询问：耳机插拔、听音 A/B、15 分钟稳定性）"]="dry-run: skipping manual-test confirmations (a real run asks item by item: headphone plug/unplug, listening A/B, 15-minute stability)"
["1）耳机插拔旁路：插上 3.5mm 耳机 → 声音应切到耳机且不受滤镜处理；拔掉 → 回到扬声器且滤镜恢复。"]="1) Headphone bypass: plug in 3.5 mm headphones -> sound should switch to the headphones, unfiltered; unplug -> back to the speakers with the filter active again."
["   原理：耳机是独立 profile/sink，不经过扬声器滤镜链。"]="   Why: headphones are a separate profile/sink and never pass through the speaker filter chain."
["耳机插拔测试是否通过（插耳机有声且音色正常、拔掉回扬声器）？"]="Did the headphone plug/unplug test pass (sound in headphones with normal tone, back to speakers when unplugged)?"
["手动：耳机插拔旁路通过"]="Manual: headphone bypass passed"
["手动：耳机插拔旁路未确认（E05 记 PENDING）"]="Manual: headphone bypass not confirmed (E05 stays PENDING)"
["2）听音 A/B：在相近响度下用同一段音乐/语音对比滤镜开与关。"]="2) Listening A/B: compare filter on vs off with the same music/speech at a similar loudness."
["   开关方法：关 = 运行 scripts/rollback.sh（移除滤镜并重启服务）；开 = 重跑本脚本（会跳过已完成步骤并重新部署）。"]="   Toggle: off = run scripts/rollback.sh (removes the filter and restarts services); on = re-run this script (skips finished steps and redeploys)."
["   注意只比较音色（人声清晰、低频、刺耳感、动态），不要只比较谁更响。"]="   Compare tone only (vocal clarity, low end, harshness, dynamics), not which one is louder."
["听音 A/B 是否已做且无破音/异味/异常振动？"]="Did you do the listening A/B, with no distortion, smell, or abnormal vibration?"
["手动：听音 A/B 通过"]="Manual: listening A/B passed"
["手动：听音 A/B 未确认（E09 记 PENDING）"]="Manual: listening A/B not confirmed (E09 stays PENDING)"
["3）15 分钟稳定性：正常播放至少 15 分钟，期间留意有无掉音/爆音；跑完后可查："]="3) 15-minute stability: play normally for at least 15 minutes, watching for dropouts/crackle; afterwards check:"
["   pw-top（看 ERR 列）与 journalctl --user -u pipewire -u wireplumber --since '15 minutes ago'"]="   pw-top (watch the ERR column) and journalctl --user -u pipewire -u wireplumber --since '15 minutes ago'"
["15 分钟稳定性测试是否已跑完且无异常？"]="Did the 15-minute stability test finish with no anomalies?"
["手动：15 分钟稳定性通过"]="Manual: 15-minute stability passed"
["手动：15 分钟稳定性未确认（E06 记 PENDING）"]="Manual: 15-minute stability not confirmed (E06 stays PENDING)"
["4）持久性（E07）：注销重登录或重启后滤镜仍在，才算通过；本次不测，记 PENDING。"]="4) Persistence (E07): passes only if the filter is still there after logout/login or reboot; not tested this run, stays PENDING."
["X13 Dolby 移植一键安装测试脚本（dry-run=%s）"]="X13 Dolby port one-shot installer (dry-run=%s)"
["工作目录：%s"]="Working directory: %s"
["日志文件：%s"]="Log file: %s"
["脚本在某步停止（退出码 %s）。完整日志：%s"]="Script stopped at some step (exit code %s). Full log: %s"
["部署已完成但后续步骤失败。如需恢复原音频，运行："]="Deployment finished but a later step failed. To restore the original audio, run:"
["尚未部署到正式目录，原音频未动。"]="Nothing was deployed to the real config dirs; original audio untouched."
["全部完成。日志：%s"]="All done. Log: %s"
["如需回滚：cd %s && scripts/rollback.sh"]="To roll back: cd %s && scripts/rollback.sh"
)

# ---- 输出与询问 / output & prompts ----
log() { local line="[$(date '+%H:%M:%S')] $(T "$*")"; echo "$line" | tee -a "$LOG"; }
ok() { log "OK: $(T "$*")"; }
fail() { log "FAIL: $(T "$*")"; }
skip() { log "SKIP: $(T "$*")"; }
note() { log " $(T "$*")"; }

ask() { # ask "问题" "默认(y/n)" → 0=是 yes, 1=否 no
local q d="${2:-n}" a
q="$(T "$1")"
if [ "$DRY_RUN" -eq 1 ]; then
log "$(T 'DRY-RUN 提问（假设回答：%s）：%s' "$d" "$q")"
[ "$d" = "y" ] && return 0 || return 1
fi
if [ "$ASSUME_YES" -eq 1 ]; then
log "$(T '提问（--yes，按默认 %s）：%s' "$d" "$q")"
[ "$d" = "y" ] && return 0 || return 1
fi
printf '%s [%s] ' "$q" "$d" | tee -a "$LOG"
read -r a </dev/tty || a="$d"
a="${a:-$d}"
echo "$a" >> "$LOG"
case "$a" in y|Y|yes|YES) return 0;; *) return 1;; esac
}

die_step() { # die_step "步骤名 step" "原因 reason" "下一步建议 next action"
fail "$(T '步骤失败：%s' "$(T "$2")")"
log "$(T '下一步建议：%s' "$(T "$3")")"
log "$(T '完整日志：%s' "$LOG")"
exit 1
}

mark_done() { grep -qx "$1" "$STATE" 2>/dev/null || echo "$1" >> "$STATE";}
is_done() { grep -qx "$1" "$STATE" 2>/dev/null;}

sha() { sha256sum "$1" 2>/dev/null | awk '{print $1}';}

# 转换用的 Python：优先系统 python3（有 numpy），其次本项目 venv
pick_python() {
if python3 -c "import numpy" 2>/dev/null; then
echo "python3"
elif [ -x "$VENV/bin/python" ] && "$VENV/bin/python" -c "import numpy" 2>/dev/null; then
echo "$VENV/bin/python"
else
echo ""
fi
}

CONVERTER="" # 在步骤 4/5 中确定

# ============================================================
# 步骤 0：预检（只读）
# ============================================================
step_preflight() {
log "== 步骤 0：预检 =="
if [ "$(id -u)" -eq 0 ]; then
die_step "预检" "请不要用 root 运行本脚本（转换器会拒绝，且生成的文件属主会错）。" \
"以普通用户运行：cd 到项目目录后执行 scripts/install.sh"
fi
ok "$(T '当前用户：%s（非 root）' "$(whoami)")"
[ -d "$WORK/driver" ] || die_step "预检" "$(T '工作目录不完整：%s 不存在。' "$WORK/driver")" "确认在项目目录下运行（scripts 的上级目录应含 driver/ 子目录）。"
if systemctl --user is-active pipewire.service >/dev/null 2>&1 \
&& systemctl --user is-active wireplumber.service >/dev/null 2>&1; then
ok "PipeWire 与 WirePlumber 正在运行"
else
die_step "预检" "PipeWire 或 WirePlumber 未运行。" \
"先确认基础音频正常：systemctl --user status pipewire wireplumber"
fi
if [ ! -f "$WORK/evidence/pw-before-install.json" ]; then
if pw-dump > "$WORK/evidence/pw-before-install.json" 2>/dev/null; then
ok "已保存部署前音频图：evidence/pw-before-install.json"
else
note "警告：pw-dump 保存失败，继续（不阻塞）"
fi
else
skip "部署前音频图已存在"
fi
# 目标 sink：CONFIG 留空时自动检测（默认 sink 是 Speaker 则用它，否则取第一个
# *Speaker* sink；都找不到用 FALLBACK_SINK）。Auto-detect the target sink.
if [ -z "$SINK" ]; then
local def_sink
def_sink="$(pactl get-default-sink 2>/dev/null || true)"
if [ -n "$def_sink" ] && printf '%s' "$def_sink" | grep -q "Speaker"; then
SINK="$def_sink"
ok "$(T '目标 sink（自动检测）：%s' "$SINK")"
else
SINK="$(pactl list sinks short 2>/dev/null | awk '{print $2}' | grep -m1 "Speaker" || true)"
if [ -n "$SINK" ]; then
ok "$(T '目标 sink（自动检测）：%s' "$SINK")"
else
SINK="$FALLBACK_SINK"
note "$(T '目标 sink（检测未果，使用兜底值）：%s' "$SINK")"
fi
fi
fi
mark_done preflight
}

# ============================================================
# 步骤 1：依赖检查与安装（唯一用 sudo 的步骤）
# ============================================================
step_deps() {
log "== 步骤 1：依赖检查与安装 =="
local missing="" p
for p in $DEPS_PKGS; do
if pacman -Q "$p" >/dev/null 2>&1; then
ok "$(T '已安装：%s %s' "$p" "$(pacman -Q "$p" | awk '{print $2}')")"
else
note "$(T '缺失：%s' "$p")"
missing="$missing $p"
fi
done
for p in $DEPS_OPTIONAL; do
pacman -Q "$p" >/dev/null 2>&1 \
&& ok "$(T '已安装（可选）：%s' "$p")" \
|| note "$(T '未安装（可选，可跳过）：%s —— innoextract 已有 standalone 备用（driver/tools）；calf 不被本次滤镜链引用' "$p")"
done
if [ -z "$missing" ]; then
skip "系统包齐全，无需安装"
mark_done deps
return 0
fi
log "$(T '缺失的必需包：%s' "$missing")"
log "说明：转换需要 python-numpy / python-scipy；滤镜链运行需要 lsp-plugins-lv2；校验需要 lilv-tools（lv2info）。"
if [ "$DRY_RUN" -eq 1 ]; then
log "$(T 'DRY-RUN：会询问是否执行 sudo pacman -S --needed%s' "$missing")"
return 0
fi
if ask "$(T '是否现在安装缺失的包（sudo pacman -S --needed%s，需输入密码；不做系统升级）？' "$missing")" "y"; then
if sudo pacman -S --needed $missing; then
ok "依赖安装完成"
else
die_step "依赖安装" "pacman 安装失败。" \
"$(T '检查网络/仓库后手动执行：sudo pacman -S --needed%s；不要做部分升级，若仓库数据库需更新请做完整系统升级后再跑本脚本。' "$missing")"
fi
else
# 退路：已有 venv 且含 numpy 时，转换仍可跑；但滤镜运行仍缺 LSP 插件
if [ -x "$VENV/bin/python" ] && "$VENV/bin/python" -c "import numpy, scipy" 2>/dev/null; then
note "用户跳过系统包安装；检测到项目 venv 已有 numpy/scipy，转换可继续，但部署后滤镜链需要 lsp-plugins-lv2 才能加载。"
log "警告：未安装 lsp-plugins-lv2 时，重启后滤镜 sink 不会出现；验证步骤会报 FAIL，届时再安装也不迟。"
else
die_step "依赖安装" "用户跳过安装，且无可用的 numpy/scipy（系统包与 venv 均无），转换无法进行。" \
"$(T '任选其一：1）重新运行本脚本并在该步选 y；2）手动执行 sudo pacman -S --needed%s 后再跑本脚本。' "$missing")"
fi
fi
mark_done deps
}

# ============================================================
# 步骤 2：驱动包（下载 + SHA256 校验）
# ============================================================
step_driver() {
log "== 步骤 2：驱动包 =="
local f="$WORK/driver/$DRIVER_FILE"
if [ -f "$f" ] && [ "$(sha "$f")" = "$DRIVER_SHA256" ]; then
ok "$(T '驱动包已存在且 SHA256 匹配：%s（Realtek Audio 6.0.9045.1，DS544157）' "$DRIVER_FILE")"
mark_done driver
return 0
fi
[ -f "$f" ] && log "$(T '警告：%s 存在但哈希不符（可能下载不完整），将重新下载。' "$DRIVER_FILE")"
log "$(T '官方地址：%s' "$DRIVER_URL")"
log "$(T '期望 SHA256：%s' "$DRIVER_SHA256")"
if [ "$DRY_RUN" -eq 1 ]; then
log "DRY-RUN：会询问是否现在下载（curl -C - 断点续传）"
return 0
fi
if ask "是否现在下载驱动包（约 124MB，curl -C - 断点续传，失败可重跑本脚本续传）？" "y"; then
# 直连失败时试本地代理 10808（某些网络环境直连不通）；先直连，失败再试代理
if curl -C - -L --max-time 1800 -o "$f" "$DRIVER_URL"; then
note "直连下载完成"
elif curl -C - -L --max-time 1800 --proxy http://127.0.0.1:10808 -o "$f" "$DRIVER_URL"; then
note "经本地代理下载完成"
else
die_step "驱动下载" "两次下载都失败（直连与本地代理 10808）。" \
"检查本机网络/代理后重跑本脚本（curl -C - 会断点续传，不用从头下载）。"
fi
if [ "$(sha "$f")" = "$DRIVER_SHA256" ]; then
ok "下载完成，SHA256 校验通过"
else
die_step "驱动下载" "$(T '文件已下载但 SHA256 不符（期望 %s，实际 %s）。' "$DRIVER_SHA256" "$(sha "$f")")" \
"$(T '删除 %s 后重跑本脚本重新下载；若反复不符，检查代理是否篡改下载内容。' "$f")"
fi
else
die_step "驱动下载" "用户跳过下载，且本地无校验通过的驱动包。" \
"$(T '手动把 n2ya116w.exe 放到 %s 后重跑本脚本（脚本会校验 SHA256）。' "$WORK/driver/")"
fi
mark_done driver
}

# ============================================================
# 步骤 3：解包与匹配（Gate B）
# ============================================================
step_unpack_match() {
log "== 步骤 3：解包与匹配（Gate B）=="
if [ -f "$TUNING" ] && [ "$(sha "$TUNING")" = "$XML_SHA256" ]; then
ok "调音 XML 已解包且 SHA256 匹配：DEV_0257_SUBSYS_17AA22AF_PCI_SUBSYS_22AF17AA.xml"
if [ -f "$WORK/evidence/driver-match.md" ]; then
skip "driver-match.md 已存在"
mark_done unpack_match
return 0
fi
fi
local inno=""
if command -v innoextract >/dev/null 2>&1; then
inno="innoextract"
elif [ -x "$WORK/driver/tools/innoextract-1.9-linux/bin/amd64/innoextract" ]; then
inno="$WORK/driver/tools/innoextract-1.9-linux/bin/amd64/innoextract"
note "使用项目自带的 innoextract 1.9（driver/tools）"
else
die_step "解包" "找不到 innoextract（7z 解不开 Inno Setup 6 的 zlb 流）。" \
"安装系统版：sudo pacman -S innoextract 后重跑本脚本。"
fi
if [ "$DRY_RUN" -eq 1 ]; then
log "$(T 'DRY-RUN：会用 %s 解包到 driver/extracted 并核对 XML 哈希与 INF 绑定行' "$inno")"
return 0
fi
log "正在解包（约 1 分钟）……"
if "$inno" -d "$WORK/driver/extracted" "$WORK/driver/$DRIVER_FILE" > "$WORK/evidence/unpack.log" 2>&1; then
ok "解包完成（日志：evidence/unpack.log）"
else
die_step "解包" "innoextract 失败，见 evidence/unpack.log。" \
"检查磁盘空间后重跑本脚本（解包可重复执行）。"
fi
if [ ! -f "$TUNING" ]; then
die_step "匹配" "$(T '解包后找不到本机调音 XML：%s' "$TUNING")" \
"Gate B 判 BLOCKED：不要用其他机型文件凑数。保留 evidence/unpack.log 供复查。"
fi
if [ "$(sha "$TUNING")" != "$XML_SHA256" ]; then
die_step "匹配" "$(T 'XML 哈希与预期不符（期望 %s，实际 %s）。' "$XML_SHA256" "$(sha "$TUNING")")" \
"Gate B 存疑：停下复查，不要继续。"
fi
local inf="$WORK/driver/extracted/code\$GetExtractPath\$/Dolby/ext_thinkpad_AIO_rtk_19h1_20h1_v6.108.104.39/dax3_ext_rtk.inf"
if grep -q "HDAUDIO\\\\FUNC_01&VEN_10EC&DEV_0257&SUBSYS_17AA22AF" "$inf" 2>/dev/null \
&& grep -q "DEV_0257_SUBSYS_17AA22AF_PCI_SUBSYS_22AF17AA.xml" "$inf" 2>/dev/null; then
ok "INF 绑定核对通过：HDAUDIO/INTELAUDIO DEV_0257 SUBSYS_17AA22AF + XML 引用行均在 dax3_ext_rtk.inf"
else
die_step "匹配" "INF 里找不到本机 codec/子系统的绑定行。" \
"Gate B 判 BLOCKED：不要用其他机型文件凑数。"
fi
ok "Gate B 通过（DAX3）：DEV_0257_SUBSYS_17AA22AF，tuning_version 10，端点 internal_speaker"
mark_done unpack_match
}

# ============================================================
# 步骤 4：上游工具（固定版本）
# ============================================================
step_upstream() {
log "== 步骤 4：上游工具（固定版本）=="
if [ -d "$UPSTREAM_DIR/.git" ]; then
local head
head="$(git -C "$UPSTREAM_DIR" rev-parse HEAD 2>/dev/null)"
if [ "$head" = "$UPSTREAM_COMMIT" ]; then
ok "$(T '上游已在固定版本：tag v2026.11.1（%s）' "$UPSTREAM_COMMIT")"
mark_done upstream
return 0
fi
log "$(T '上游已存在但版本不是固定提交（当前 %s），将切换到 v2026.11.1。' "$head")"
fi
if [ "$DRY_RUN" -eq 1 ]; then
log "$(T 'DRY-RUN：会 clone（或 checkout）上游到 tag v2026.11.1（%s）' "$UPSTREAM_COMMIT")"
return 0
fi
if [ ! -d "$UPSTREAM_DIR/.git" ]; then
if ! git clone "$UPSTREAM_URL" "$UPSTREAM_DIR" 2>&1 | tee -a "$LOG"; then
# 直连 GitHub 不通时试本地代理
log "直连 clone 失败，改走本地代理 10808 重试……"
export HTTPS_PROXY=http://127.0.0.1:10808 HTTP_PROXY=http://127.0.0.1:10808
git clone "$UPSTREAM_URL" "$UPSTREAM_DIR" 2>&1 | tee -a "$LOG" \
|| die_step "上游获取" "git clone 失败（直连与代理均失败）。" "检查本机网络/代理后重跑本脚本。"
fi
fi
git -C "$UPSTREAM_DIR" checkout -q "v2026.11.1" 2>&1 | tee -a "$LOG" \
|| die_step "上游获取" "checkout v2026.11.1 失败。" "检查上游目录状态后重跑本脚本。"
local head
head="$(git -C "$UPSTREAM_DIR" rev-parse HEAD)"
[ "$head" = "$UPSTREAM_COMMIT" ] \
&& ok "$(T '上游固定完成：%s' "$head")" \
|| die_step "上游获取" "$(T 'checkout 后提交号不符（期望 %s，实际 %s）。' "$UPSTREAM_COMMIT" "$head")" "不要用未验证的版本继续。"
CONVERTER="$(pick_python)"
[ -n "$CONVERTER" ] \
&& ok "$(T '转换用 Python：%s（numpy 可用）' "$CONVERTER")" \
|| die_step "上游获取" "没有可用的 numpy（系统 python3 与 venv 均无）。" \
"回到步骤 1 安装 python-numpy/python-scipy，或建 venv 装 numpy/scipy 后重跑本脚本。"
mark_done upstream
}

# ============================================================
# 步骤 5：离线试转换（staging，不动活跃音频配置）
# ============================================================
step_staging() {
    log "== 步骤 5：离线试转换（staging）=="
    local py
    py="$(pick_python)"
    [ -n "$py" ] || die_step "试转换" "没有可用的 numpy（系统 python3 与 venv 均无）。" \
        "回到步骤 1 安装 python-numpy/python-scipy 后重跑本脚本。"
    CONVERTER="$py"
    local conv="$UPSTREAM_DIR/dolby_to_pipewire.py"
    local stage_pw="$WORK/staging/pw" stage_ws="$WORK/staging/wp-scripts" stage_wc="$WORK/staging/wp-conf"
    if [ -f "$stage_pw/$CONF_NAME" ] && [ -f "$stage_pw/$IRS_NAME" ]; then
        if [ "$DRY_RUN" -eq 0 ] && ask "$(T 'staging 已有生成好的 %s，是否跳过重新生成（选否会重做）？' "$CONF_NAME")" "y"; then
            skip "staging 已存在，复用"
            mark_done staging
            return 0
        fi
    fi
    log "列出端点与 profile（--list）："
    "$py" "$conv" "$TUNING" --list 2>&1 | tee -a "$LOG" \
        || die_step "试转换" "--list 失败。" "检查 TUNING 路径与上游版本。"
    log "试运行（--dry-run，不写系统）："
    "$py" "$conv" "$TUNING" --target-sink "$SINK" --profile "$PROFILE" --dry-run 2>&1 | tee -a "$LOG" \
        || die_step "试转换" "--dry-run 失败。" "看上面输出定位（常见于 numpy 缺失或 XML 不支持）。"
    if [ "$DRY_RUN" -eq 1 ]; then
        log "DRY-RUN：会用 --no-activate 生成 staging（不重启、不部署）"
        return 0
    fi
    log "生成 staging（--no-activate）："
    rm -f "$stage_pw/$CONF_NAME" "$stage_pw/$IRS_NAME" # 转换器拒绝覆盖已存在文件，重做前先清掉旧的
    "$py" "$conv" "$TUNING" --target-sink "$SINK" --profile "$PROFILE" --prefix "$PREFIX" \
        --pipewire-confd-dir "$stage_pw" --wireplumber-scripts-dir "$stage_ws" \
        --wireplumber-confd-dir "$stage_wc" --no-activate 2>&1 | tee -a "$LOG" \
        || die_step "试转换" "staging 生成失败。" "看上面输出；不要跳过校验直接部署。"
    # ---- 校验 staging ----
    [ -f "$stage_pw/$CONF_NAME" ] || die_step "试转换校验" "$(T 'staging 缺少 %s。' "$CONF_NAME")" "检查转换输出。"
    [ -f "$stage_pw/$IRS_NAME" ] || die_step "试转换校验" "$(T 'staging 缺少 %s。' "$IRS_NAME")" "检查转换输出。"
    local irs_info
    irs_info="$(file "$stage_pw/$IRS_NAME")"
    echo "$irs_info" | grep -q "48000 Hz" \
        && ok "$(T 'IR：48000 Hz 立体声（%s）' "$irs_info")" \
        || die_step "试转换校验" "$(T 'IR 采样率异常：%s' "$irs_info")" "停下复查，不要部署。"
    grep -q "http://lsp-plug.in/plugins/lv2/mb_compressor_stereo" "$stage_pw/$CONF_NAME" \
        && grep -q "http://lsp-plug.in/plugins/lv2/limiter_stereo" "$stage_pw/$CONF_NAME" \
        && ok "插件 URI：LSP 多段压缩 + LSP 限幅器（保护滤镜在链内）" \
        || die_step "试转换校验" "conf 里找不到预期的 LSP 插件 URI。" "检查转换输出是否用了别的插件。"
    grep -q "$SINK" "$stage_pw/$CONF_NAME" \
        && ok "$(T '目标 sink：%s' "$SINK")" \
        || die_step "试转换校验" "conf 里目标 sink 不是本机扬声器 sink。" "停下复查。"
    if [ -n "$(ls -A "$stage_ws" 2>/dev/null)" ]; then
        note "注意：staging 生成了扬声器端口 hook（wp-scripts 非空）。本机扬声器 sink 只有一个 Speaker 端口，预期是不装 hook；请核对 hook 内容后再继续。"
        ls "$stage_ws" | tee -a "$LOG"
    else
        ok "无端口 hook（符合预期：扬声器 sink 只有一个 Speaker 端口，耳机走独立 profile/sink）"
    fi
    ok "$(T 'staging 生成并校验通过：%s + %s' "$stage_pw/$CONF_NAME" "$IRS_NAME")"
    mark_done staging
}

# ============================================================
# 步骤 6：备份现有配置
# ============================================================
step_backup() {
    log "== 步骤 6：备份现有配置 =="
    if [ "$DRY_RUN" -eq 1 ]; then
        skip "dry-run：跳过实际备份（正式运行时会备份 ~/.config/pipewire、~/.config/wireplumber、~/.local/share/wireplumber/scripts 并生成清单）"
        return 0
    fi
    local stamp
    stamp="$(date +%Y%m%d-%H%M%S)"
    local bdir="$WORK/backup/$stamp"
    if [ -f "$WORK/backup/backup-info-$stamp.txt" ] || ls "$WORK"/backup/backup-info-*.txt >/dev/null 2>&1; then
        skip "已有备份记录（backup/backup-info-*.txt），复用最近一份"
        mark_done backup
        return 0
    fi
    mkdir -p "$bdir"
    {
        echo "备份时间：$(date '+%Y-%m-%d %H:%M:%S %Z')"
        echo "备份目录：$bdir"
        echo ""
        echo "--- 默认输出与音量（部署前）---"
        export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
        wpctl status 2>&1 | head -n 20
        pactl info 2>&1 | grep -i "default sink"
        echo ""
        echo "--- 三个配置目录的事先状态 ---"
    } > "$WORK/backup/backup-info-$stamp.txt"
    local d
    for d in "$HOME/.config/pipewire" "$HOME/.config/wireplumber" "$HOME/.local/share/wireplumber/scripts"; do
        if [ -d "$d" ]; then
            cp -a -- "$d" "$bdir/" && {
                echo "已备份：$d -> $bdir/$(basename "$d")（$(find "$d" -type f | wc -l) 个文件）" | tee -a "$WORK/backup/backup-info-$stamp.txt"
                find "$d" -type f -exec sha256sum {} + 2>/dev/null >> "$WORK/backup/backup-info-$stamp.txt"
            } || die_step "备份" "$(T '复制 %s 失败。' "$d")" "检查磁盘空间后重跑本脚本。"
        else
            echo "不存在（记录）：$d" | tee -a "$WORK/backup/backup-info-$stamp.txt"
        fi
    done
    ok "$(T '备份完成：%s（清单：backup/backup-info-%s.txt）' "$bdir" "$stamp")"
    mark_done backup
}

# ============================================================
# 步骤 7：部署到正式目录（用与 staging 相同的输入重新生成）
# ============================================================
step_deploy() {
    log "== 步骤 7：部署到正式目录 =="
    local py
    py="$(pick_python)"
    [ -n "$py" ] || die_step "部署" "没有可用的 numpy。" "回到步骤 1 安装依赖后重跑本脚本。"
    local conv="$UPSTREAM_DIR/dolby_to_pipewire.py"
    local confdir="$HOME/.config/pipewire/pipewire.conf.d"
    local wsdir="$HOME/.local/share/wireplumber/scripts"
    local wcdir="$HOME/.config/wireplumber/wireplumber.conf.d"
    if [ -f "$confdir/$CONF_NAME" ] && [ -f "$confdir/$IRS_NAME" ]; then
        if [ "$DRY_RUN" -eq 0 ] && ask "$(T '正式目录已有 %s，是否跳过重新部署（选否会重做）？' "$CONF_NAME")" "y"; then
            skip "正式目录已有部署文件，复用"
            mark_done deploy
            return 0
        fi
    fi
    log "$(T '将部署：%s + %s（另有 WirePlumber hook 文件时一并部署）' "$confdir/$CONF_NAME" "$IRS_NAME")"
    log "注意：本次只写 PipeWire/WirePlumber 的用户配置目录，不动其他配置。"
    if [ "$DRY_RUN" -eq 1 ]; then
        log "DRY-RUN：会用与 staging 相同的命令重新生成到正式目录（--no-activate，不重启）"
        return 0
    fi
    ask "是否部署到正式目录？" "y" || die_step "部署" "用户取消部署。" "随时重跑本脚本继续（已完成的步骤会跳过）。"
    mkdir -p "$confdir" "$wsdir" "$wcdir"
    # 记录部署前就已存在的文件（回滚时要恢复原文件，而不是删除）
    local pre_existing=""
    [ -f "$confdir/$CONF_NAME" ] && pre_existing="$pre_existing $confdir/$CONF_NAME"
    [ -f "$confdir/$IRS_NAME" ] && pre_existing="$pre_existing $confdir/$IRS_NAME"
    rm -f "$confdir/$CONF_NAME" "$confdir/$IRS_NAME" # 同上：重做部署前先清掉旧文件（原文件已在步骤 6 备份）
    "$py" "$conv" "$TUNING" --target-sink "$SINK" --profile "$PROFILE" --prefix "$PREFIX" --no-activate 2>&1 | tee -a "$LOG" \
        || die_step "部署" "生成正式配置失败。" "看上面输出；staging 仍在，可先检查 staging 输出。"
    [ -f "$confdir/$CONF_NAME" ] && [ -f "$confdir/$IRS_NAME" ] \
        || die_step "部署" "正式目录缺少生成的文件。" "$(T '检查 %s。' "$confdir")"
    # 与 staging 的差异应只有 .irs 绝对路径
    if diff <(sed "s|$WORK/staging/pw|$confdir|g" "$WORK/staging/pw/$CONF_NAME") "$confdir/$CONF_NAME" >/dev/null 2>&1; then
        ok "正式 conf 与 staging 一致（仅 .irs 路径不同）"
    else
        note "$(T '警告：正式 conf 与 staging 有超出路径的差异，请核对：diff staging/pw/%s %s' "$CONF_NAME" "$confdir/$CONF_NAME")"
        diff "$WORK/staging/pw/$CONF_NAME" "$confdir/$CONF_NAME" | head -n 20 | tee -a "$LOG"
        ask "差异如上，是否继续（选否则停下人工核对）？" "y" \
            || die_step "部署" "用户因差异取消。" "核对差异后重跑本脚本。"
    fi
    # ---- 写回滚清单 ----
    local stamp manifest
    stamp="$(date +%Y%m%d-%H%M%S)"
    manifest="$WORK/backup/manifest-$stamp.txt"
    {
        echo "# rollback manifest $stamp — 部署：$PREFIX music（DAX3，DS544157）"
        echo "# 格式：<sha256>\t<kind>\t<path>\t<backup_path>"
    } > "$manifest"
    local f bpath kind
    for f in "$confdir/$CONF_NAME" "$confdir/$IRS_NAME"; do
        if echo "$pre_existing" | grep -qF "$f"; then
            kind="modified"
            # 备份目录结构是 backup/<stamp>/pipewire/...；按实际位置找原文件副本
            bpath="$(find "$WORK/backup" -path "*$(basename "$(dirname "$f")")/$(basename "$f")" -type f 2>/dev/null | head -n 1)"
            [ -n "$bpath" ] || bpath="(备份中未找到原文件，需人工核对)"
        else
            kind="added"
            bpath="-"
        fi
        printf '%s\t%s\t%s\t%s\n' "$(sha "$f")" "$kind" "$f" "$bpath" >> "$manifest"
    done
    # WirePlumber hook 文件（若有）同样登记
    for f in "$wsdir"/* "$wcdir"/*; do
        [ -f "$f" ] || continue
        # 只登记本次部署时间前后新增/变化的文件：以 staging 的 hook 清单为准
        if [ -n "$(ls -A "$WORK/staging/wp-scripts" 2>/dev/null)" ] && grep -q "$(basename "$f")" "$WORK/staging/wp-scripts"/* 2>/dev/null; then
            printf '%s\t%s\t%s\t%s\n' "$(sha "$f")" "added" "$f" "-" >> "$manifest"
        fi
    done
    ok "$(T '部署完成；回滚清单：%s' "$manifest")"
    mark_done deploy
}

# ============================================================
# 步骤 8：重启音频服务（会短暂断声）
# ============================================================
step_restart() {
    log "== 步骤 8：重启音频服务 =="
    log "警告：这一步会重启 pipewire / pipewire-pulse / wireplumber，音频会短暂中断（约数秒），正在播放的内容会停一下。"
    if [ "$DRY_RUN" -eq 1 ]; then
        log "DRY-RUN：会询问是否重启音频服务"
        return 0
    fi
    ask "是否现在重启音频服务？" "y" || die_step "重启服务" "用户取消重启（未部署的滤镜不会生效）。" \
        "可稍后手动重启：systemctl --user restart pipewire.service pipewire-pulse.service wireplumber.service；或重跑本脚本。"
    if systemctl --user restart pipewire.service pipewire-pulse.service wireplumber.service; then
        ok "音频服务重启命令已发出"
    else
        die_step "重启服务" "systemctl --user restart 失败。" \
            "检查：systemctl --user status pipewire wireplumber；失败时可运行 scripts/rollback.sh 回滚。"
    fi
    sleep 3
    if systemctl --user is-active pipewire.service pipewire-pulse.service wireplumber.service >/dev/null 2>&1; then
        ok "三个服务均为 active"
    else
        systemctl --user is-active pipewire.service pipewire-pulse.service wireplumber.service | tee -a "$LOG"
        die_step "重启服务" "重启后有服务不是 active。" \
            "检查 journal：journalctl --user -u pipewire -u wireplumber -b；必要时运行 scripts/rollback.sh 回滚。"
    fi
    mark_done restart
}

# ============================================================
# 步骤 9：自动化验证（doctor / 音频图 / 滤镜链路 / journal）
# ============================================================
step_verify() {
    log "== 步骤 9：自动化验证 =="
    if [ "$DRY_RUN" -eq 1 ]; then
        skip "dry-run：跳过自动化验证（未部署，音频图中不会有滤镜节点，验证留待正式运行）"
        mark_done verify
        return 0
    fi
    local py
    py="$(pick_python)"
    [ -n "$py" ] || die_step "验证" "没有可用的 numpy。" "回到步骤 1 安装依赖后重跑本脚本。"
    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    log "--- doctor ---"
    "$py" "$UPSTREAM_DIR/dolby_to_pipewire.py" --doctor 2>&1 | tee -a "$LOG" \
        || note "警告：--doctor 返回非零（见上文），继续其他检查。"
    log "--- 服务与输出设备 ---"
    wpctl status 2>&1 | head -n 15 | tee -a "$LOG"
    pactl list sinks short 2>&1 | tee -a "$LOG" | grep -q "HiFi__Speaker__sink" \
        && ok "扬声器 sink 存在" \
        || die_step "验证" "扬声器 sink 不见了。" "运行 scripts/rollback.sh 回滚后检查。"
    log "--- 保存部署后音频图 ---"
    pw-dump > "$WORK/evidence/pw-after.json" 2>/dev/null && ok "已保存 evidence/pw-after.json" \
        || die_step "验证" "pw-dump 失败。" "检查 PipeWire 是否正常运行。"
    log "--- 滤镜节点与链路 ---"
    python3 - "$WORK/evidence/pw-after.json" <<'PYEOF' 2>&1 | tee -a "$LOG"
import json, os, sys
EN = os.environ.get("UI_LANG") == "en"
def L(zh, en):
    return en if EN else zh
d = json.load(open(sys.argv[1]))
nodes = {}
for n in d:
    if n.get("type") == "PipeWire:Interface:Node":
        props = n.get("info", {}).get("props", {})
        name = props.get("node.name", "")
        if name:
            nodes[name] = props
eff_in = "effect_input.X13_OEM_Music_Balanced"
eff_out = "effect_output.X13_OEM_Music_Balanced"
print(L("effect_input 节点：", "effect_input node:"), L("存在", "present") if eff_in in nodes else L("缺失", "missing"))
print(L("effect_output 节点：", "effect_output node:"), L("存在", "present") if eff_out in nodes else L("缺失", "missing"))
links = []
for n in d:
    if n.get("type") == "PipeWire:Interface:Link":
        info = n.get("info", {})
        links.append((info.get("output-node-id"), info.get("input-node-id")))
print(L("链路总数：", "total links:"), len(links))
sys.exit(0 if eff_in in nodes and eff_out in nodes else 1)
PYEOF
    if [ "${PIPESTATUS[0]}" -eq 0 ]; then
        ok "滤镜节点已加载（effect_input/effect_output 均存在）"
    else
        die_step "验证" "滤镜节点未出现在音频图中（sink 未加载滤镜链）。" \
            "常见原因：lsp-plugins-lv2 未安装。安装后重启服务：sudo pacman -S lsp-plugins-lv2，然后 systemctl --user restart pipewire wireplumber；或运行 scripts/rollback.sh 回滚。"
    fi
    log "--- 播放流是否经过滤镜（需配合播放）---"
    log "请现在播放一段音频（音乐/语音均可，保持播放），然后按回车。"
    if [ "$DRY_RUN" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ]; then
        printf '%s' "$(T '播放中？按回车继续检查…… ')" | tee -a "$LOG"
        read -r _ </dev/tty || true
    fi
    pw-dump > "$WORK/evidence/pw-after-playing.json" 2>/dev/null
    python3 - "$WORK/evidence/pw-after-playing.json" <<'PYEOF' 2>&1 | tee -a "$LOG"
import json, os, sys
EN = os.environ.get("UI_LANG") == "en"
def L(zh, en):
    return en if EN else zh
d = json.load(open(sys.argv[1]))
by_id = {}
for n in d:
    if n.get("type") == "PipeWire:Interface:Node":
        by_id[n.get("id")] = n.get("info", {}).get("props", {}).get("node.name", "")
streams = [v for v in by_id.values() if v and ("Audio/Source" in v or v.startswith("effect_") or "Firefox" in v or "Chromium" in v or "mpv" in v or "vlc" in v)]
print(L("播放相关节点：", "playback-related nodes:"), streams if streams else L("（未发现正在播放的应用流——可能没在播，或应用名不在列表里）", "(no playing application stream found — maybe nothing is playing, or the app name is not in the list)"))
links = []
for n in d:
    if n.get("type") == "PipeWire:Interface:Link":
        info = n.get("info", {})
        o, i = by_id.get(info.get("output-node-id"), "?"), by_id.get(info.get("input-node-id"), "?")
        if "effect_input.X13_OEM_Music_Balanced" in (o, i):
            links.append(f"{o} -> {i}")
print(L("经过滤镜的链路：", "links through the filter:"))
for l in links:
    print("  ", l)
print(L("结论：", "conclusion:"), L("有播放流经过滤镜", "a playback stream passes through the filter") if links else L("未观察到播放流经过滤镜（请确认正在播放后重查）", "no playback stream observed through the filter (make sure something is playing and check again)"))
PYEOF
    log "--- journal 错误检查（重启后至今）---"
    local errs
    errs="$(journalctl --user -u pipewire -u pipewire-pulse -u wireplumber --since "10 minutes ago" --no-pager 2>/dev/null | grep -iE "error|failed|segfault" | grep -v "Failed to load module.*module-echo-cancel" | head -n 10)"
    if [ -z "$errs" ]; then
        ok "journal 无新增 error/failed（近 10 分钟）"
    else
        echo "$errs" | tee -a "$LOG"
        note "上面是 journal 里的 error/failed 行，请人工判断是否与本次滤镜有关；无关可继续。"
    fi
    ok "自动化验证完成"
    mark_done verify
}

# ============================================================
# 步骤 10：手动测试提示（听音 A/B、耳机插拔、稳定性）
# ============================================================
step_manual() {
    log "== 步骤 10：手动测试提示（以下由用户本人确认，脚本不代劳）=="
    if [ "$DRY_RUN" -eq 1 ]; then
        skip "dry-run：跳过手动测试确认（正式运行时会逐项询问：耳机插拔、听音 A/B、15 分钟稳定性）"
        mark_done manual
        return 0
    fi
    log "1）耳机插拔旁路：插上 3.5mm 耳机 → 声音应切到耳机且不受滤镜处理；拔掉 → 回到扬声器且滤镜恢复。"
    log "   原理：耳机是独立 profile/sink，不经过扬声器滤镜链。"
    if ask "耳机插拔测试是否通过（插耳机有声且音色正常、拔掉回扬声器）？" "n"; then
        ok "手动：耳机插拔旁路通过"
    else
        log "手动：耳机插拔旁路未确认（E05 记 PENDING）"
    fi
    log "2）听音 A/B：在相近响度下用同一段音乐/语音对比滤镜开与关。"
    log "   开关方法：关 = 运行 scripts/rollback.sh（移除滤镜并重启服务）；开 = 重跑本脚本（会跳过已完成步骤并重新部署）。"
    log "   注意只比较音色（人声清晰、低频、刺耳感、动态），不要只比较谁更响。"
    if ask "听音 A/B 是否已做且无破音/异味/异常振动？" "n"; then
        ok "手动：听音 A/B 通过"
    else
        log "手动：听音 A/B 未确认（E09 记 PENDING）"
    fi
    log "3）15 分钟稳定性：正常播放至少 15 分钟，期间留意有无掉音/爆音；跑完后可查："
    log "   pw-top（看 ERR 列）与 journalctl --user -u pipewire -u wireplumber --since '15 minutes ago'"
    if ask "15 分钟稳定性测试是否已跑完且无异常？" "n"; then
        ok "手动：15 分钟稳定性通过"
    else
        log "手动：15 分钟稳定性未确认（E06 记 PENDING）"
    fi
    log "4）持久性（E07）：注销重登录或重启后滤镜仍在，才算通过；本次不测，记 PENDING。"
    mark_done manual
}

# ============================================================
# 主流程
# ============================================================
on_exit() {
    local code=$?
    if [ "$code" -ne 0 ]; then
        echo "----"
        echo "$(T '脚本在某步停止（退出码 %s）。完整日志：%s' "$code" "$LOG")"
        if is_done deploy; then
            echo "$(T '部署已完成但后续步骤失败。如需恢复原音频，运行：')"
            echo "  cd $WORK && scripts/rollback.sh"
        else
            echo "$(T '尚未部署到正式目录，原音频未动。')"
        fi
    fi
}
trap on_exit EXIT

log "============================================================"
log "$(T 'X13 Dolby 移植一键安装测试脚本（dry-run=%s）' "$DRY_RUN")"
log "$(T '工作目录：%s' "$WORK")"
log "$(T '日志文件：%s' "$LOG")"
log "============================================================"

step_preflight
step_deps
step_driver
step_unpack_match
step_upstream
step_staging
step_backup
step_deploy
step_restart
step_verify
step_manual

log "============================================================"
log "$(T '全部完成。日志：%s' "$LOG")"
log "$(T '如需回滚：cd %s && scripts/rollback.sh' "$WORK")"
log "============================================================"
exit 0
