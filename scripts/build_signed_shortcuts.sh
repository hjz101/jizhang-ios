#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${REPO_ROOT}/App/JiZhangApp/Resources/Shortcuts"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/jizhang-shortcuts.XXXXXX")"
UNSIGNED_DIR="${TMP_DIR}/unsigned"
SIGNED_DIR="${TMP_DIR}/signed"

cleanup() {
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

if ! command -v python3 >/dev/null 2>&1; then
    echo "错误：未找到 python3 / Error: python3 is required." >&2
    exit 1
fi

if ! command -v shortcuts >/dev/null 2>&1; then
    echo "错误：未找到 macOS shortcuts CLI / Error: macOS 'shortcuts' command is required." >&2
    exit 1
fi

mkdir -p "${UNSIGNED_DIR}" "${SIGNED_DIR}"

python3 - "${UNSIGNED_DIR}" <<'PY'
import os
import plistlib
import sys
import uuid

out_dir = sys.argv[1]
bundle_id = "com.local.jizhang"
app_name = "记账"

def base_shortcut(actions, input_classes, glyph_number, start_color):
    return {
        "WFWorkflowActions": actions,
        "WFWorkflowClientVersion": "2600.0.4",
        "WFWorkflowHasOutputFallback": False,
        "WFWorkflowHasShortcutInputVariables": False,
        "WFWorkflowIcon": {
            "WFWorkflowIconGlyphNumber": glyph_number,
            "WFWorkflowIconStartColor": start_color,
        },
        "WFWorkflowImportQuestions": [],
        "WFWorkflowInputContentItemClasses": input_classes,
        "WFWorkflowMinimumClientVersion": 900,
        "WFWorkflowMinimumClientVersionString": "900",
        "WFWorkflowOutputContentItemClasses": [],
        "WFWorkflowTypes": ["ActionExtension", "NCWidget", "WatchKit"],
    }

def action_output_ref(output_uuid, output_name):
    return {
        "WFSerializationType": "WFTextTokenAttachment",
        "Value": {
            "OutputName": output_name,
            "OutputUUID": output_uuid,
            "Type": "ActionOutput",
        },
    }

# 1. 截屏自动记账.shortcut: 截屏 -> ParsePaymentScreenshotIntent
screenshot_uuid = str(uuid.uuid4()).upper()
parse_screenshot_uuid = str(uuid.uuid4()).upper()
screenshot_shortcut = base_shortcut(
    actions=[
        {
            "WFWorkflowActionIdentifier": "is.workflow.actions.takescreenshot",
            "WFWorkflowActionParameters": {
                "UUID": screenshot_uuid,
            },
        },
        {
            "WFWorkflowActionIdentifier": f"{bundle_id}.ParsePaymentScreenshotIntent",
            "WFWorkflowActionParameters": {
                "AppIntentDescriptor": {
                    "AppIntentIdentifier": "ParsePaymentScreenshotIntent",
                    "BundleIdentifier": bundle_id,
                    "Name": app_name,
                },
                "UUID": parse_screenshot_uuid,
                "autoSaveHighConfidence": False,
                "screenshot": action_output_ref(screenshot_uuid, "截屏"),
            },
        },
    ],
    input_classes=["WFImageContentItem"],
    glyph_number=59761,
    start_color=4292093695,
)

# 2. 智能导入账单.shortcut: 选择文件 -> ImportBillFileIntent
pick_file_uuid = str(uuid.uuid4()).upper()
import_bill_uuid = str(uuid.uuid4()).upper()
import_bill_shortcut = base_shortcut(
    actions=[
        {
            "WFWorkflowActionIdentifier": "is.workflow.actions.documentpicker.open",
            "WFWorkflowActionParameters": {
                "SelectMultiple": False,
                "UUID": pick_file_uuid,
            },
        },
        {
            "WFWorkflowActionIdentifier": f"{bundle_id}.ImportBillFileIntent",
            "WFWorkflowActionParameters": {
                "AppIntentDescriptor": {
                    "AppIntentIdentifier": "ImportBillFileIntent",
                    "BundleIdentifier": bundle_id,
                    "Name": app_name,
                },
                "UUID": import_bill_uuid,
                "billFile": action_output_ref(pick_file_uuid, "文件"),
            },
        },
    ],
    input_classes=[
        "WFGenericFileContentItem",
        "WFPDFContentItem",
        "WFStringContentItem",
    ],
    glyph_number=59843,
    start_color=463140863,
)

templates = [
    ("截屏自动记账.shortcut", screenshot_shortcut),
    ("智能导入账单.shortcut", import_bill_shortcut),
]

for filename, payload in templates:
    path = os.path.join(out_dir, filename)
    with open(path, "wb") as fp:
        plistlib.dump(payload, fp, fmt=plistlib.FMT_BINARY)
PY

TEMPLATES=("截屏自动记账.shortcut" "智能导入账单.shortcut")

for name in "${TEMPLATES[@]}"; do
    plutil -lint "${UNSIGNED_DIR}/${name}" >/dev/null
done

for name in "${TEMPLATES[@]}"; do
    echo "正在签名：${name} ..."
    if ! sign_output="$(shortcuts sign --mode anyone --input "${UNSIGNED_DIR}/${name}" --output "${SIGNED_DIR}/${name}" 2>&1)"; then
        cat >&2 <<EOF
签名失败：${name}
${sign_output}

原因说明（中文）：
  iOS 15+ 会强制拒绝未签名的 .shortcut 文件。macOS 的 \`shortcuts sign --mode anyone\` 需要本机已登录 iCloud 账号。
  请在「系统设置 → Apple 账户」登录 iCloud 后重新运行：scripts/build_signed_shortcuts.sh
  未生成或写入任何未签名文件；App 内原生 AppShortcutsProvider 与 ShortcutsLink() 仍可离线直接使用。

Reason (English):
  iOS 15+ rejects unsigned .shortcut files. Running \`shortcuts sign --mode anyone\` requires macOS to be signed in to iCloud.
  Sign in to iCloud in System Settings, then re-run scripts/build_signed_shortcuts.sh.
  No unsigned files were copied into App/JiZhangApp/Resources/Shortcuts/.
EOF
        exit 1
    fi
done

mkdir -p "${OUT_DIR}"
for name in "${TEMPLATES[@]}"; do
    mv -f "${SIGNED_DIR}/${name}" "${OUT_DIR}/${name}"
    echo "已输出签名模板：${OUT_DIR}/${name}"
done
