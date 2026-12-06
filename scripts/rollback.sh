#!/usr/bin/env bash
# rollback.sh — Precisely roll back a deployment made by install.sh
#               (ThinkPad X13 Gen 1 Dolby tuning port to PipeWire).
#               界面语言按系统语言自动切换（zh* → 中文，其他 → English）。
#
# Driven by backup/manifest-*.txt (written by the deploy step). Only files
# listed in the manifest are touched. Manifest format (tab-separated):
#   <sha256>\t<kind>\t<path>\t<backup_path>
#     kind=added    : file created by the deploy; deleted only if its hash
#                     still matches the manifest
#     kind=modified : pre-existing file overwritten by the deploy; restored
#                     from backup_path
#     kind=dir      : empty directory created by the deploy; removed if empty
# Never rm -rf a whole config directory. On any out-of-manifest change it
# reports a conflict instead of overwriting.
# 依据 backup/manifest 清单精确回滚，只处理清单内文件，绝不整目录删除；
# 遇到清单外变更先报告冲突，不覆盖。
#
# Usage / 用法: scripts/rollback.sh [--yes] [--manifest FILE]
#   --yes       no prompts (includes restarting the audio services)
#   --manifest  manifest file (default: newest backup/manifest-*.txt,
#               else backup/manifest.txt)
# Run as your normal user, no sudo. Exit codes: 0 = clean rollback;
# 1 = partial rollback (conflicts, see output); 2 = usage/manifest error.
set -u

WORK="$(cd "$(dirname "$0")/.." && pwd)"
MANIFEST=""
YES=0

# ---- UI language / 界面语言 (LC_ALL > LANG; zh* -> Chinese, else English) ----
UI_LANG=en
case "${LC_ALL:-${LANG:-}}" in zh*|ZH*) UI_LANG=zh ;; esac
declare -A MSG_EN=(
["用法: %s [--yes] [--manifest FILE]"]="Usage: %s [--yes] [--manifest FILE]"
["  从 backup/manifest 清单精确回滚本次部署，不动清单外的文件。"]="  Roll back this deployment precisely from the backup/manifest; files outside the manifest are untouched."
["未知参数: %s"]="Unknown argument: %s"
["FAIL: 找不到回滚清单（%s/backup/manifest-*.txt）"]="FAIL: rollback manifest not found (%s/backup/manifest-*.txt)"
["下一步：确认是否已部署；未部署则无需回滚。"]="Next step: check whether anything was deployed; if not, no rollback is needed."
["回滚清单：%s"]="Rollback manifest: %s"
["工作目录：%s"]="Working directory: %s"
["SKIP: 已不存在：%s"]="SKIP: no longer exists: %s"
["OK: 删除新增文件：%s"]="OK: removed added file: %s"
["FAIL: 删不掉：%s"]="FAIL: cannot delete: %s"
["CONFLICT: 文件已被改动（哈希与部署时不符），跳过不删：%s"]="CONFLICT: file changed since deployment (hash mismatch), not deleting: %s"
["  部署时哈希：%s"]="  hash at deploy time: %s"
["  当前哈希：%s"]="  current hash: %s"
["CONFLICT: 备份副本缺失，无法恢复：%s（应有备份 %s）"]="CONFLICT: backup copy missing, cannot restore: %s (expected backup %s)"
["OK: 恢复被删的原文件：%s"]="OK: restored deleted original file: %s"
["FAIL: 恢复失败：%s"]="FAIL: restore failed: %s"
["OK: 恢复原文件：%s"]="OK: restored original file: %s"
["CONFLICT: 文件在部署后被改动过，不覆盖：%s"]="CONFLICT: file changed after deployment, not overwriting: %s"
["  备份在：%s（可人工核对后恢复）"]="  backup at: %s (review manually, then restore)"
["OK: 删除新建空目录：%s"]="OK: removed created empty directory: %s"
["SKIP: 目录非空，保留：%s"]="SKIP: directory not empty, keeping: %s"
["SKIP: 目录已不存在：%s"]="SKIP: directory already gone: %s"
["WARN: 清单里有未知类型，跳过：%s %s"]="WARN: unknown kind in manifest, skipping: %s %s"
["删除：%s 个；恢复：%s 个；跳过：%s 个；冲突：%s 个"]="Removed: %s; restored: %s; skipped: %s; conflicts: %s"
["有冲突未处理。请先人工核对上面列出的文件，再决定是否继续。"]="Unresolved conflicts. Review the files listed above manually before deciding how to continue."
["是否仍要重启音频服务以应用已完成的回滚？"]="Restart the audio services anyway to apply the completed part of the rollback?"
["已停止，未重启服务。"]="Stopped; services not restarted."
["是否重启音频服务（pipewire / pipewire-pulse / wireplumber）以应用回滚？会短暂断声。"]="Restart the audio services (pipewire / pipewire-pulse / wireplumber) to apply the rollback? Audio will cut out briefly."
["OK: 音频服务已重启"]="OK: audio services restarted"
["FAIL: 音频服务重启失败，请检查：systemctl --user status pipewire wireplumber"]="FAIL: audio service restart failed; check: systemctl --user status pipewire wireplumber"
["---- 验证 ----"]="---- verification ----"
["回滚部分完成（有 %s 个冲突待人工处理）。"]="Rollback partially complete (%s conflict(s) need manual handling)."
["回滚完成。"]="Rollback complete."
)
T() { local fmt="$1"; shift; local out="$fmt"
  if [ "$UI_LANG" = en ]; then out="${MSG_EN[$fmt]:-$fmt}"; fi
  if [ $# -gt 0 ]; then printf "$out" "$@"; else printf '%s' "$out"; fi }
m() { echo "$(T "$1")"; }

usage() {
    T '用法: %s [--yes] [--manifest FILE]' "$0"; echo
    m "  从 backup/manifest 清单精确回滚本次部署，不动清单外的文件。"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --yes) YES=1; shift ;;
        --manifest) MANIFEST="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) T '未知参数: %s' "$1" >&2; echo >&2; usage >&2; exit 2 ;;
    esac
done

if [ -z "$MANIFEST" ]; then
    MANIFEST="$(ls -t "$WORK"/backup/manifest-*.txt 2>/dev/null | head -n 1)"
    [ -z "$MANIFEST" ] && [ -f "$WORK/backup/manifest.txt" ] && MANIFEST="$WORK/backup/manifest.txt"
fi
[ -n "$MANIFEST" ] && [ -f "$MANIFEST" ] || { T 'FAIL: 找不到回滚清单（%s/backup/manifest-*.txt）' "$WORK" >&2; echo >&2; m "下一步：确认是否已部署；未部署则无需回滚。" >&2; exit 2; }

T '回滚清单：%s' "$MANIFEST"; echo
T '工作目录：%s' "$WORK"; echo

ask() { # ask "问题" [默认答案 y/n]；--yes 时一律按默认走
    local q="$1" d="${2:-n}" a
    q="$(T "$q")"
    if [ "$YES" -eq 1 ]; then return 0; fi
    printf '%s [%s] ' "$q" "$d"
    read -r a </dev/tty || a="$d"
    a="${a:-$d}"
    case "$a" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

sha() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }

CONFLICTS=0
REMOVED=0
RESTORED=0
SKIPPED=0

while IFS=$'\t' read -r hash kind path backup; do
    [ -z "$hash" ] && continue
    case "$hash" in \#*) continue ;; esac
    case "$kind" in
        added)
            if [ ! -e "$path" ]; then
                T 'SKIP: 已不存在：%s' "$path"; echo; SKIPPED=$((SKIPPED+1))
            elif [ "$(sha "$path")" = "$hash" ]; then
                rm -f -- "$path" && { T 'OK: 删除新增文件：%s' "$path"; echo; REMOVED=$((REMOVED+1)); } \
                    || { T 'FAIL: 删不掉：%s' "$path"; echo; CONFLICTS=$((CONFLICTS+1)); }
            else
                T 'CONFLICT: 文件已被改动（哈希与部署时不符），跳过不删：%s' "$path"; echo
                T '  部署时哈希：%s' "$hash"; echo
                T '  当前哈希：%s' "$(sha "$path")"; echo
                CONFLICTS=$((CONFLICTS+1))
            fi
            ;;
        modified)
            if [ ! -f "$backup" ]; then
                T 'CONFLICT: 备份副本缺失，无法恢复：%s（应有备份 %s）' "$path" "$backup"; echo
                CONFLICTS=$((CONFLICTS+1))
            elif [ ! -e "$path" ]; then
                cp -a -- "$backup" "$path" && { T 'OK: 恢复被删的原文件：%s' "$path"; echo; RESTORED=$((RESTORED+1)); } \
                    || { T 'FAIL: 恢复失败：%s' "$path"; echo; CONFLICTS=$((CONFLICTS+1)); }
            elif [ "$(sha "$path")" = "$hash" ]; then
                cp -a -- "$backup" "$path" && { T 'OK: 恢复原文件：%s' "$path"; echo; RESTORED=$((RESTORED+1)); } \
                    || { T 'FAIL: 恢复失败：%s' "$path"; echo; CONFLICTS=$((CONFLICTS+1)); }
            else
                T 'CONFLICT: 文件在部署后被改动过，不覆盖：%s' "$path"; echo
                T '  部署时哈希：%s' "$hash"; echo
                T '  当前哈希：%s' "$(sha "$path")"; echo
                T '  备份在：%s（可人工核对后恢复）' "$backup"; echo
                CONFLICTS=$((CONFLICTS+1))
            fi
            ;;
        dir)
            if [ -d "$path" ]; then
                if rmdir -- "$path" 2>/dev/null; then
                    T 'OK: 删除新建空目录：%s' "$path"; echo; REMOVED=$((REMOVED+1))
                else
                    T 'SKIP: 目录非空，保留：%s' "$path"; echo; SKIPPED=$((SKIPPED+1))
                fi
            else
                T 'SKIP: 目录已不存在：%s' "$path"; echo; SKIPPED=$((SKIPPED+1))
            fi
            ;;
        *) T 'WARN: 清单里有未知类型，跳过：%s %s' "$kind" "$path"; echo ;;
    esac
done < "$MANIFEST"

echo "----"
T '删除：%s 个；恢复：%s 个；跳过：%s 个；冲突：%s 个' "$REMOVED" "$RESTORED" "$SKIPPED" "$CONFLICTS"; echo

if [ "$CONFLICTS" -gt 0 ]; then
    m "有冲突未处理。请先人工核对上面列出的文件，再决定是否继续。"
    ask "是否仍要重启音频服务以应用已完成的回滚？" "y" || { m "已停止，未重启服务。"; exit 1; }
fi

if ask "是否重启音频服务（pipewire / pipewire-pulse / wireplumber）以应用回滚？会短暂断声。" "y"; then
    if systemctl --user restart pipewire.service pipewire-pulse.service wireplumber.service; then
        m "OK: 音频服务已重启"
    else
        m "FAIL: 音频服务重启失败，请检查：systemctl --user status pipewire wireplumber"
        exit 1
    fi
    sleep 2
    systemctl --user is-active pipewire.service pipewire-pulse.service wireplumber.service
    m "---- 验证 ----"
    if command -v wpctl >/dev/null 2>&1; then
        export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
        wpctl status 2>&1 | head -n 12
    fi
fi

if [ "$CONFLICTS" -gt 0 ]; then
    T '回滚部分完成（有 %s 个冲突待人工处理）。' "$CONFLICTS"; echo
    exit 1
fi
m "回滚完成。"
exit 0
