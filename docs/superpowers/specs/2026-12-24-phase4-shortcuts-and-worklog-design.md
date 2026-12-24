# Phase 4 设计文档：快捷指令智能导账单、每日工时台账与智能打卡提醒

- **日期**：2026-12-24
- **状态**：待确认（Builder Check 后提交审阅）
- **基线版本**：`JiZhang v0.3.0`（iOS 26.0+，Liquid Glass，免费 Apple Personal Team，100% 本地离线优先）
- **前置设计文档**：`docs/superpowers/specs/2026-12-24-ios-bookkeeping-design.md`

---

## 1. 目标与意图（Why & Goals）

为个人自用记账补齐两块高频刚需：
1. **快捷指令一键导账单（通道 B）**：把已有的微信/支付宝/建行账单导入管线无缝暴露到苹果「快捷指令」App，支持从「自动化与智能解析」页面直达苹果快捷指令集合，并提供可本地签名的 `.shortcut` 复合模板生成脚本。
2. **每日工时台账与防打扰定时提醒**：同时支持**月薪制**（同时看标准折算时薪与当月实际时薪，直观感受加班对时薪的稀释）与**小时工制**（按日/班次累加应得、一键结薪入账），支持在工作项目上**固定加班倍率**（无 / 1.0x / 1.5x / 2.0x / 3.0x）并在每日打卡时按需微调，辅以不打扰已打卡用户的本地定时提醒。

### Non-Goals & Anti-Goals
- **不引入付费开发者能力**：零 APNs 远程推送、零 CloudKit、零 App Groups；所有 Intent 严格主 App 进程内运行，提醒使用本地 `UNUserNotificationCenter`。
- **绝不把预估日薪/未结工时直接混入真实账户余额**：未发薪或未结算的每日工时只记录在私有工时台账中，只有用户明确执行「工资条确认」或「小时工一键结薪入账」后，才生成真实 `income` 交易。
- **绝不把工时与薪资隐私泄露到情侣共享账本**：`work_profiles`、`work_logs` 为严格设备本地私有表，**永不写入 `sync_outbox`**，永不跨设备同步（保留在本地 SQLite 备份与 `.jizhangbackup` 的 `export.json` 中）。
- **绝不打包未签名 `.shortcut` 文件**：iOS 15+ 强制拒绝未签名 `.shortcut` 文件；本机实测 `shortcuts sign --mode anyone` 需要 macOS 登录 iCloud，因此在未登录 iCloud 环境下不伪造不可导入文件，改以原生 `AppShortcutsProvider` + `ShortcutsLink()` 立即可用，并附带 `scripts/build_signed_shortcuts.sh` 供用户登录 iCloud 后一键生成并内置签名模板。
- **绝不引入浮点金额或浮点时长误差**：金额全程 `Int64`（分）+ `Decimal`，工时全程整数分钟（`Int`），加班倍率全程整数百分比（`overtime_multiplier_bps`，如 `150` = `1.5x`）。
- **零新增 SPM 第三方依赖**。

---

## 2. 方案对比与已确认选型（Approaches）

| 维度 | 备选方案 | 最终选型与理由 |
| :--- | :--- | :--- |
| **账单快捷指令导入** | A. 系统「用其他应用打开」(`CFBundleDocumentTypes`)<br>B. `ImportBillFileIntent` + `JiZhangAppShortcuts` + 原生 `ShortcutsLink()` + 可选已签名 `.shortcut` 模板脚本 | **选 B（用户已选）**。用户可在苹果快捷指令中串联「选择文件/接收共享 → 智能导入账单文件」或直接从 App 内一键跳转苹果快捷指令集合；配合 App 内文件暂存交接，无缝支持加密 ZIP 输密码与列映射预览。 |
| **工时账务隔离** | A. 每日打卡直接写入一笔真实 `income` 交易<br>B. 独立私有工时台账（`work_profiles` + `work_logs`）+ 按需结薪生成真实 `income` | **选 B**。避免未到账工资虚增银行卡余额与现金流；小时工支持任意区间一键结薪并防重复结算，月薪制联动现有工资条计算真实时薪。 |
| **每日提醒调度** | A. 单条 `repeats: true` 每日固定通知<br>B. 滚动调度未来 7 天单日 `UNCalendarNotificationTrigger` | **选 B**。当天一旦打卡或标记休息，自动撤销当天未触发的提醒，避免「已经打完卡晚上还被弹窗骚扰」，且天然支持自定义提醒星期（工作日/每天）。 |

---

## 3. 核心功能设计

### 3.1 通道 B：快捷指令智能导入账单与一键直达

1. **新增 `ImportBillFileIntent`（`App/JiZhangApp/Automation/JiZhangAppIntents.swift`）**：
   - `title`: `"智能导入账单文件"`
   - `openAppWhenRun = true`（确保加密 ZIP 密码弹窗、通用列映射、重复交易核对都能顺畅展示，无死胡同）
   - 参数：`@Parameter(title: "账单文件", supportedContentTypes: [.zip, .commaSeparatedText, .pdf, UTType(filenameExtension: "xlsx") ?? .data]) var billFile: IntentFile`
   - 执行逻辑：
     - 将 `billFile` 拷贝到沙盒暂存目录 `Application Support/JiZhang/StagedImports/<UUID>/<sanitizedFileName>`（与 `BillImportCenterView` 现有临时目录清理逻辑统一管理，旧暂存超过 24 小时自动清理）；
     - 将暂存请求写入 `AppEnvironment.pendingStagedImportURL`（并发送 `.jiZhangStagedImportReceived` 通知）；
     - 返回中文播报 `"已收到账单文件，正在打开账单导入中心进行智能识别。"`。
   - 同步注册到 `JiZhangAppShortcuts`（短语如 `"用\(.applicationName)导入账单"`），安装 App 后立即可在苹果「快捷指令」App 内看到并添加到主屏幕/共享表单。

2. **App 内接收与自动拉起导入中心**：
   - `RootTabView` 监听 `environment.pendingStagedImportURL`：收到暂存文件时，自动以 sheet（或导航）打开 `BillImportCenterView(initialStagedFileURL:)`，立刻触发 `BillAutoDetector` 自动识别（加密 ZIP 自动弹密码框，未知 CSV/XLSX 自动进通用列映射，已知账单直接展示去重预览），关闭或导入完成后清除 `pendingStagedImportURL` 并清理暂存文件。

3. **「自动化与智能解析」页面升级（`AutomationSetupView.swift`）**：
   - 顶部增加 **「一键打开苹果快捷指令」** 卡片：
     - 内置原生 SwiftUI **`ShortcutsLink()`**（iOS 26 原生组件，点击直接跳到苹果「快捷指令」App 中的「记账」快捷指令集合，零签名要求、100% 离线可用）；
     - 若 App Bundle 内检测到已签名的 `.shortcut` 模板文件（`Resources/Shortcuts/*.shortcut`），展示 **「一键导入预设快捷指令模板」** 按钮，通过系统分享/快捷指令打开；若未内置签名文件，展示一行轻量说明，指引在已登录 iCloud 的 Mac 上执行仓库脚本 `scripts/build_signed_shortcuts.sh` 即可生成并打包签名模板；
     - 保留并增强 Apple Pay / 建行 95533 个人自动化引导卡片，提供 **「打开快捷指令自动化」** 按钮（`shortcuts://create-automation`）与一键复制 `"95533"`。

4. **本地签名脚本（`scripts/build_signed_shortcuts.sh`）**：
   - 使用 `python3`（`plistlib`）生成两份标准 `.shortcut` 模板（`截屏自动记账.shortcut`、`智能导入账单.shortcut`）并调用 `shortcuts sign --mode anyone` 签名输出到 `App/JiZhangApp/Resources/Shortcuts/`；未登录 iCloud 时输出清晰错误提示并安全退出。

---

### 3.2 每日工时台账（`Packages/LedgerCore` + Liquid Glass UI）

#### 数据库迁移：`v5_work_hours_ledger`
在 `DatabaseManager.swift` 新增第 5 版增量迁移（延续自动迁移前快照保护），新增两张** strictly local/private** 表（**不加入 `SyncableEntityType` 与 `sync_outbox`**）：

1. **`work_profiles`（工作/计薪项目，仅绑定个人账本 `kind = 'personal'`）**：
   - `id TEXT PRIMARY KEY`
   - `ledger_id TEXT NOT NULL REFERENCES ledgers(id)`
   - `name TEXT NOT NULL`（如「主业开发」「周末兼职」）
   - `pay_mode TEXT NOT NULL CHECK (pay_mode IN ('monthly', 'hourly'))`
   - `currency_code TEXT NOT NULL DEFAULT 'CNY'`
   - `monthly_salary_minor INTEGER NULL CHECK (monthly_salary_minor IS NULL OR monthly_salary_minor > 0)`（`monthly` 必填）
   - `standard_monthly_minutes INTEGER NOT NULL DEFAULT 10440 CHECK (standard_monthly_minutes > 0)`（默认 `21.75 * 8 * 60 = 10440` 分钟 = 174 小时）
   - `hourly_rate_minor INTEGER NULL CHECK (hourly_rate_minor IS NULL OR hourly_rate_minor > 0)`（`hourly` 必填）
   - `default_regular_minutes INTEGER NOT NULL DEFAULT 480 CHECK (default_regular_minutes > 0 AND default_regular_minutes <= 1440)`（默认 8 小时 = 480 分钟）
   - `default_overtime_multiplier_bps INTEGER NOT NULL DEFAULT 0 CHECK (default_overtime_multiplier_bps IN (0, 100, 150, 200, 300))`（**固定在工作项目上的默认加班倍率**：`0`=无加班费，`100`=1.0x，`150`=1.5x，`200`=2.0x，`300`=3.0x；创建 UI 层面 `monthly` 默认选 `0`（无加班费），`hourly` 默认选 `100`（1.0x 原时薪），均可自由切换固定）
   - `default_account_id TEXT NULL REFERENCES accounts(id)`（小时工结薪默认入账账户，不可为 `receivable` 或已归档，且必须满足 `account.currency_code == profile.currency_code`，否则抛 `currencyMismatch`）
   - **不可变性规则（Builder Check 明确）**：一旦某个 `work_profile` 下存在任意未删除的 `work_logs`，禁止修改该项目的 `pay_mode`（`monthly` ↔ `hourly`）与 `currency_code`（抛 `cannotChangePayModeWithLogs` / `cannotChangeCurrencyWithLogs`），避免历史应得快照混杂口径。
   - `is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))`
   - `sort_order INTEGER NOT NULL DEFAULT 0`
   - `created_at INTEGER NOT NULL`、`updated_at INTEGER NOT NULL`、`deleted_at INTEGER NULL`

2. **`work_logs`（每日工时打卡记录）**：
   - `id TEXT PRIMARY KEY`
   - `ledger_id TEXT NOT NULL REFERENCES ledgers(id)`
   - `profile_id TEXT NOT NULL REFERENCES work_profiles(id)`
   - `work_date TEXT NOT NULL`（格式 `"YYYY-MM-DD"`，本地日历日期）
   - `is_rest_day INTEGER NOT NULL DEFAULT 0 CHECK (is_rest_day IN (0, 1))`（标记休息日时 `regular_minutes = 0, overtime_minutes = 0`）
   - `regular_minutes INTEGER NOT NULL DEFAULT 0 CHECK (regular_minutes >= 0 AND regular_minutes <= 1440)`
   - `overtime_minutes INTEGER NOT NULL DEFAULT 0 CHECK (overtime_minutes >= 0 AND overtime_minutes <= 1440)`（约束 `regular_minutes + overtime_minutes <= 1440`）
   - `overtime_multiplier_bps INTEGER NOT NULL DEFAULT 0 CHECK (overtime_multiplier_bps IN (0, 100, 150, 200, 300))`（默认继承 `profile.default_overtime_multiplier_bps`，单日可覆盖为无/1x/1.5x/2x/3x）
   - `computed_earned_minor INTEGER NOT NULL DEFAULT 0 CHECK (computed_earned_minor >= 0)`（按当时薪资参数精确计算的该日应得/加班费快照，避免日后涨薪篡改历史记录）
   - `settled_transaction_id TEXT NULL REFERENCES transactions(id)`（仅小时工结薪后回写；若对应交易在账本中被软删除，`TransactionRepository.softDeleteTransaction` 同步将其置回 `NULL`，恢复为未结状态）
   - `note TEXT NULL`
   - `created_at INTEGER NOT NULL`、`updated_at INTEGER NOT NULL`、`deleted_at INTEGER NULL`
   - 唯一部分索引：`CREATE UNIQUE INDEX idx_work_logs_profile_date_active ON work_logs(profile_id, work_date) WHERE deleted_at IS NULL;`（同一工作项目每天唯一一条有效打卡，重复打卡自动更新）

#### 精确薪资与时薪计算规则（全 `Int64` + `Decimal`，Plain 四舍五入到分）
- **标准折算时薪（月薪制）**：
  - `standardHourlyRateMinor = round(Decimal(monthlySalaryMinor) * 60 / Decimal(standardMonthlyMinutes))`
- **当月实际折算时薪（月薪制，两种口径并列展示）**：
  - 口径 1（按配置月薪 + 当月该项目的已计加班费）：`actualHourlyByProfileMinor = totalLoggedMinutes > 0 ? round(Decimal(monthlySalaryMinor + totalOvertimeEarnedMinor) * 60 / Decimal(totalLoggedMinutes)) : nil`（无加班费时 `totalOvertimeEarnedMinor = 0`，加班直接拉低实际时薪；有 1.5x/2x 加班费时准确反映实际综合时薪）
  - 口径 2（若当月已录 `SalaryRecord` 实发工资条）：同时展示按当月实发净薪算出的 `actualHourlyByNetPayMinor = totalLoggedMinutes > 0 ? round(Decimal(netPayMinor) * 60 / Decimal(totalLoggedMinutes)) : nil`（基于当前选中月薪项目的工时计算，UI 标注「按账本月实发 ÷ 本项目工时」）
- **单日 `computed_earned_minor`**：
  - **小时工制（`hourly`）**：
    - 正常工时应得：`Decimal(hourlyRateMinor) * Decimal(regularMinutes) / 60`
    - 加班工时应得：若 `overtimeMultiplierBps > 0` 则 `Decimal(hourlyRateMinor) * Decimal(overtimeMinutes) * Decimal(overtimeMultiplierBps) / 6000`；若用户显式选择 `overtimeMultiplierBps == 0` 则加班费计 `0`（无薪加班，UI 明确提示，且小时工新建默认选中 `100` 即 `1.0x` 原时薪）
    - 合计后一次性 `NSDecimalRound(..., 0, .plain)` 转 `Int64`。
  - **月薪制（`monthly`）**：
    - 正常工时已包含在固定月薪中（不重复按日计薪）；
    - 若 `overtimeMinutes > 0 && overtimeMultiplierBps > 0`，则记录当日额外加班费：`round(Decimal(monthlySalaryMinor) * Decimal(overtimeMinutes) * Decimal(overtimeMultiplierBps) / (Decimal(standardMonthlyMinutes) * 100))`；若 `overtimeMultiplierBps == 0`（无加班费），`computed_earned_minor = 0`，但加班分钟数计入 `totalLoggedMinutes`，直接拉低「当月实际折算时薪」。
- **小时工一键结薪入账与双向不变量（`settleWorkLogs`）**：
  - 接收 `profileID`、`logIDs`（必须均为未结、非休息日、`computedEarnedMinor > 0` 且属于同一 `hourly` profile）、`accountID`（必须同账本、非归档、非应收、且 `account.currencyCode == profile.currencyCode`）、`categoryID`（默认选「工资」收入分类）、`occurredAt`、`actorID`；
  - **隐私脱敏边界（对齐 `SalaryRepository`）**：写入真实账本 `transactions`（及 `sync_outbox`）的结薪 `income` 交易固定使用脱敏摘要 `"工时结算"`（`merchant = nil`），不把私人雇主/项目名与工时备注写入 `sync_outbox`；
  - 在单个 `database.writer.write` 事务中调用 `TransactionRepository.createIncome(in:_:)`，并批量回写所选 `work_logs.settled_transaction_id = tx.id`；
  - **防漂移双向锁**：
    1. 已结薪的 `work_log`（`settled_transaction_id != nil`）禁止直接编辑或删除（抛 `workLogAlreadySettled`，提示先删除对应结薪收入交易后再改）；
    2. `TransactionRepository.updateTransaction` 禁止直接修改被未删除 `work_logs.settled_transaction_id` 引用的结薪交易金额或账户（复用/新增引用保护错误），防止账本金额与工时台账脱节；
    3. 当用户在明细页软删除该笔结薪 `income` 交易时，`TransactionRepository.softDeleteTransaction` 原子将关联 `work_logs.settled_transaction_id` 置回 `NULL`，立刻恢复为可重新结算状态。

#### 备份兼容性
- `BackupService.swift` 的 `export.json` 新增可选字段 `workProfiles: [WorkProfile]?`、`workLogs: [WorkLog]?`（保持对旧版备份包的完全向后兼容，且永不涉及 Keychain 或 `sync_outbox`）。

#### UI 落点（Liquid Glass）
- **资产页（`AssetsTabView`）**：在「薪资与工资条」区域旁新增 **「工时与计薪」** Liquid Glass 卡片（仅在个人账本显示），展示今日打卡状态、本月总工时、月薪双口径时薪（标准时薪 vs 实际时薪）或小时工未结金额，点击进入 `WorkHoursHomeView`。
- **明细页（`LedgerTabView`）**：若当前个人账本存在活跃工作项目且今日未打卡（且已开启提醒），在顶部展示可一键打卡的轻量提醒条（点击打开快速打卡弹窗）。
- **工时主页（`WorkHoursHomeView`）**：
  - 顶部工作项目切换胶囊 + 新建/编辑项目弹窗（可固定月薪/时薪、标准月工时、默认班次、**固定加班倍率**）；
  - 本月汇总卡片：月薪制并排展示「标准折算时薪」「实际折算时薪（月薪 / 实发）」+「本月总工时（正常 + 加班）」+「预估加班费」；小时工制展示「本月总工时」「本月总应得」「未结金额 + 一键结薪入账按钮」；
  - 每日打卡卡片（1 键「正常 8h」、1 键「今天休息」、或自定义小时 + 加班小时 + 倍率胶囊：默认选中项目固定倍率，可单日改选 `无 / 1x / 1.5x / 2x / 3x`）；
  - 当月日历/每日记录列表（支持补录历史日期、编辑、删除）+ 顶部快捷入口打开「打卡提醒设置」。

---

### 3.3 每日防打扰本地定时提醒（`WorkNotificationScheduler`）

1. **配置持久化（`AppEnvironment` / `UserDefaults`，非敏感偏好）**：
   - `workReminderEnabled: Bool`（默认 `false`，用户开启时申请 `UNUserNotificationCenter` 通知权限）
   - `workReminderHour: Int`（默认 `21`）、`workReminderMinute: Int`（默认 `0`）
   - `workReminderWeekdays: Set<Int>`（`1...7`，1=周日…7=周六；默认周一至周五 `[2, 3, 4, 5, 6]`，支持一键切换「工作日」「每天」「自定义」）

2. **滚动 7 天防打扰调度（多账本与多项目语义明确）**：
   - **目标个人账本解析**：若当前 `activeLedgerID` 是个人账本则用之；否则自动回退到最早创建的未删除个人账本（`kind = 'personal' ORDER BY created_at ASC, id ASC`），确保切换到情侣共享账本时个人工时提醒不失效；
   - **项目排序**：活跃项目按 `sort_order ASC, created_at ASC, id ASC` 排序；
   - 标识前缀：`jizhang.work_reminder.YYYY-MM-DD`（最多挂 7 条，远低于 iOS 64 条上限）；
   - 每次在 App 回到前台、修改提醒设置、或新增/编辑/删除 `WorkLog` 后重新同步：
     - 清除旧的 `jizhang.work_reminder.*` 待发通知；
     - 若开启提醒且目标个人账本存在至少 1 个活跃 `WorkProfile`，遍历未来 7 天（含今天）：跳过不在 `workReminderWeekdays` 内的日期、跳过今天时间已过或**当天所有活跃项目均已打卡/休息**的日期，为其余日期注册单次 `UNCalendarNotificationTrigger(dateMatching: repeats: false)`。
   - 通知内容：标题 `"今天上了几个小时班？"`，正文 `"轻点记录今日工时，或长按快捷打卡。"`，附带 `categoryIdentifier = "WORK_LOG_REMINDER"`。

3. **交互式通知动作与直达打卡**：
   - 在 `JiZhangApp` 注册 `UNUserNotificationCenterDelegate` 与通知分类 `"WORK_LOG_REMINDER"`：
     - Action 1（`"WORK_LOG_NORMAL"`，`"正常打卡"`）：定位目标个人账本中**第一个今日尚未打卡的活跃项目**（避免覆盖已打卡项目），按其 `default_regular_minutes`（0 加班）写入今日 `WorkLog` 并重算通知调度；
     - Action 2（`"WORK_LOG_REST"`，`"今天休息"`）：将目标个人账本中**所有今日尚未打卡的活跃项目**标记为休息日（保留已记录工时的项目），并自动撤销今日提醒；
     - 默认点击通知：设置 `AppEnvironment.pendingOpenWorkLogDate = "YYYY-MM-DD"`，唤醒 App 后 `RootTabView` 自动弹出今日工时打卡弹窗。

---

## 4. 留给实现者决定的细节（Left to Builder）

- 具体的 SF Symbols 图标、卡片圆角与 Liquid Glass 强调色搭配（遵循 `LiquidGlassTheme.swift` 既有 token）。
- `WorkHoursHomeView` 中按月切换与补录日期选择器的具体控件排布。
- `scripts/build_signed_shortcuts.sh` 中 `.shortcut` plist 的动作图标颜色编号与工作流字段细节。
- 工时与提醒相关单元测试的测试夹具构造方式。
