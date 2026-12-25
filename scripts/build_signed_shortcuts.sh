#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${REPO_ROOT}/App/JiZhangApp/Resources/Shortcuts"
DIST_DIR="${REPO_ROOT}/dist/shortcuts"
BUNDLE_ID="${BUNDLE_ID:-com.local.jizhang}"
UNSIGNED_ONLY=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --bundle-id)
            BUNDLE_ID="$2"
            shift 2
            ;;
        --unsigned-only)
            UNSIGNED_ONLY=1
            shift
            ;;
        *)
            echo "未知参数：$1" >&2
            echo "用法：$0 [--bundle-id com.local.jizhang] [--unsigned-only]" >&2
            exit 1
            ;;
    esac
done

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

if [[ "${UNSIGNED_ONLY}" -eq 0 ]] && ! command -v shortcuts >/dev/null 2>&1; then
    echo "错误：未找到 macOS shortcuts CLI / Error: macOS 'shortcuts' command is required." >&2
    exit 1
fi

mkdir -p "${UNSIGNED_DIR}" "${SIGNED_DIR}"

python3 - "${UNSIGNED_DIR}" "${BUNDLE_ID}" <<'PY'
import os
import plistlib
import sys
import uuid

out_dir = sys.argv[1]
bundle_id = sys.argv[2]
app_name = "记账"

def base_shortcut(actions, input_classes, glyph_number, start_color, workflow_types=None):
    return {
        "WFQuickActionSurfaces": [],
        "WFWorkflowActions": actions,
        "WFWorkflowClientVersion": "3218.0.9",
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
        "WFWorkflowTypes": workflow_types or ["Watch", "WFWorkflowTypeShowInSearch"],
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

# 1. 记账-自动记账.shortcut:
#    对标「咔皮记账-自动记账」：
#    隐藏控制中心 -> 等待 1 秒 -> 截屏 -> 从输入获取图像 -> 调用「记账 · 识别支付截图记账」
hide_cc_uuid = str(uuid.uuid4()).upper()
screenshot_uuid = str(uuid.uuid4()).upper()
detect_image_uuid = str(uuid.uuid4()).upper()
parse_screenshot_uuid = str(uuid.uuid4()).upper()

auto_bookkeeping_shortcut = base_shortcut(
    actions=[
        {
            "WFWorkflowActionIdentifier": "com.apple.ShortcutsActions.ShowControlCenterAction",
            "WFWorkflowActionParameters": {
                "AppIntentDescriptor": {
                    "AppIntentIdentifier": "ShowControlCenterAction",
                    "BundleIdentifier": "com.apple.ShortcutsActions",
                    "Name": "ShortcutsActions",
                    "TeamIdentifier": "0000000000",
                },
                "UUID": hide_cc_uuid,
                "operation": "hide",
            },
        },
        {
            "WFWorkflowActionIdentifier": "is.workflow.actions.delay",
            "WFWorkflowActionParameters": {},
        },
        {
            "WFWorkflowActionIdentifier": "is.workflow.actions.takescreenshot",
            "WFWorkflowActionParameters": {
                "UUID": screenshot_uuid,
            },
        },
        {
            "WFWorkflowActionIdentifier": "is.workflow.actions.detect.images",
            "WFWorkflowActionParameters": {
                "UUID": detect_image_uuid,
                "WFInput": action_output_ref(screenshot_uuid, "截屏"),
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
                "ShowWhenRun": True,
                "UUID": parse_screenshot_uuid,
                "autoSaveHighConfidence": True,
                "screenshot": action_output_ref(detect_image_uuid, "图像"),
            },
        },
    ],
    input_classes=["WFImageContentItem"],
    glyph_number=61440,
    start_color=1440408063,
    workflow_types=["Watch", "WFWorkflowTypeShowInSearch"],
)

# 2. 记账-智能导入账单.shortcut: 选择文件 -> ImportBillFileIntent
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
    workflow_types=["ActionExtension", "NCWidget", "Watch", "WFWorkflowTypeShowInSearch"],
)

# 3. 记账-语音一句记账.shortcut: 听写文本 -> NaturalLanguageLogIntent
dictate_uuid = str(uuid.uuid4()).upper()
nl_log_uuid = str(uuid.uuid4()).upper()
voice_log_shortcut = base_shortcut(
    actions=[
        {
            "WFWorkflowActionIdentifier": "is.workflow.actions.dictatetext",
            "WFWorkflowActionParameters": {
                "UUID": dictate_uuid,
                "WFSpeechLanguage": "zh-CN",
            },
        },
        {
            "WFWorkflowActionIdentifier": f"{bundle_id}.NaturalLanguageLogIntent",
            "WFWorkflowActionParameters": {
                "AppIntentDescriptor": {
                    "AppIntentIdentifier": "NaturalLanguageLogIntent",
                    "BundleIdentifier": bundle_id,
                    "Name": app_name,
                },
                "ShowWhenRun": True,
                "UUID": nl_log_uuid,
                "autoSaveHighConfidence": True,
                "utterance": action_output_ref(dictate_uuid, "听写文本"),
            },
        },
    ],
    input_classes=["WFStringContentItem"],
    glyph_number=59753,
    start_color=4274264319,
    workflow_types=["Watch", "WFWorkflowTypeShowInSearch"],
)

templates = [
    ("记账-自动记账.shortcut", auto_bookkeeping_shortcut),
    ("记账-智能导入账单.shortcut", import_bill_shortcut),
    ("记账-语音一句记账.shortcut", voice_log_shortcut),
]

for filename, payload in templates:
    path = os.path.join(out_dir, filename)
    with open(path, "wb") as fp:
        plistlib.dump(payload, fp, fmt=plistlib.FMT_BINARY)
PY

TEMPLATES=("记账-自动记账.shortcut" "记账-智能导入账单.shortcut" "记账-语音一句记账.shortcut")

for name in "${TEMPLATES[@]}"; do
    plutil -lint "${UNSIGNED_DIR}/${name}" >/dev/null
done

if [[ "${UNSIGNED_ONLY}" -eq 1 ]]; then
    mkdir -p "${DIST_DIR}"
    for name in "${TEMPLATES[@]}"; do
        cp -f "${UNSIGNED_DIR}/${name}" "${DIST_DIR}/${name%.shortcut}-unsigned.shortcut"
        echo "已输出未签名模板（仅用于检查或后续签名）：${DIST_DIR}/${name%.shortcut}-unsigned.shortcut"
    done
    exit 0
fi

for name in "${TEMPLATES[@]}"; do
    echo "正在签名（Bundle ID: ${BUNDLE_ID}）：${name} ..."
    if ! sign_output="$(shortcuts sign --mode anyone --input "${UNSIGNED_DIR}/${name}" --output "${SIGNED_DIR}/${name}" 2>&1)"; then
        cat >&2 <<EOF
签名失败：${name}
${sign_output}

原因说明（中文）：
  iOS 15+ 会强制拒绝未签名的 .shortcut 文件。macOS 的 \`shortcuts sign --mode anyone\` 需要本机已登录 iCloud 账号。
  请在「系统设置 → Apple 账户」登录 iCloud 后重新运行：scripts/build_signed_shortcuts.sh
  如果侧载时签名工具修改了 Bundle ID，可加参数：scripts/build_signed_shortcuts.sh --bundle-id <你的实际BundleID>
EOF
        exit 1
    fi
done

mkdir -p "${OUT_DIR}" "${DIST_DIR}"
for name in "${TEMPLATES[@]}"; do
    cp -f "${SIGNED_DIR}/${name}" "${DIST_DIR}/${name}"
    mv -f "${SIGNED_DIR}/${name}" "${OUT_DIR}/${name}"
    echo "已输出签名模板：${OUT_DIR}/${name} & ${DIST_DIR}/${name}"
done
