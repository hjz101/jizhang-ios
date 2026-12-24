# 个人 iOS 原生记账 App 设计文档

- **日期**：2026-12-24
- **状态**：待用户最终确认（已完成 Builder Review 并补齐边界裁定）
- **目标平台**：iOS 26.0+（原生 SwiftUI + Swift 6，开发环境 Xcode 27.2）
- **使用定位**：个人作品自用，预留「情侣共享账本」同步与权限接口

---

## 1. 背景与设计意图

用户日常主要使用「咔皮记账」，认可其低摩擦录入与清爽卡片感，但现有市面产品同时存在四类核心痛点：
1. **隐私与智能对立**：AI 记账需将全部消费与备注上传云端大模型；纯本地产品则自动化门槛高。
2. **复杂真实账务易乱账**：电商拆单、多次部分退款冲抵原消费、AA 垫付/公司报销、信用卡账单日与免息期、**固定发薪日与工资条明细（税前/个税/五险一金/公积金/实发）**难以在一个顺手的产品里同时算清。
3. **银行与多平台流水接入割裂**：微信、支付宝及各家银行卡流水导入去重粗糙，内部转账与信用卡还款常被重复计入收支。
4. **个人自用签名现实**：无付费 Apple 开发者账号（Personal Team），无法使用 CloudKit 与 App Groups，且每 7 天需重签——数据安全与未来情侣共享扩展不能绑定苹果付费生态。

本项目的核心目标：**以“咔皮式极速顺手的前台体验”承接“严密不乱账的准复式本地底座”**，纯端侧隐私优先，分三期交付，第一期即可真机装上稳定自用。

---

## 2. 目标、非目标与反目标

### 2.1 目标（Goals）
- **极速日常记账**：冷启动可直达记账键盘，3 秒完成普通收支录入，保留清爽卡片式视觉与微触感。
- **真实账务算得清**：原生支持 7 类账务事件——支出（支持多分类拆单）、收入、账户转账/还款、多次部分退款冲抵、AA/报销挂账核销（含未收回转个人核销）、月度工资条自动拆分入账（实发入工资卡 + 公积金入公积金账户 + 个税/社保记录）、以及余额校准/手动投资估值调整。
- **多源账单零焦虑接入**：支持微信（`.xlsx`/`.csv`/加密 `.zip`）、支付宝（`.csv`/`.zip`）、**中国建设银行（优先精做储蓄卡/信用卡导出模板与 95533 动账短信）**及通用 CSV/XLSX 列映射增量去重导入，并支持 iOS 原生快捷指令（Apple Pay 交易触发、银行动账短信触发、轻点背面截图本地 `Vision` OCR）。
- **低维护洞察**：清晰呈现净资产、信用卡账单周期与免息期、预算消耗节奏、周期订阅扣费预警与消费异常复盘。
- **情侣共享预留（独立账本隔离模式）**：共享账本与个人账本严格隔离，使用独立共享/虚拟账户（如“共同生活费”“男方出/女方出”），不联动个人银行卡与个人工资条；底层通过多账本、成员归属、软删除与 Outbox 变更队列预留同步接口，未来可零改造业务层接入 `SupabaseSyncAdapter`（免费可用）或 `CloudKitSyncAdapter`。
- **绝对数据安全**：支持绑定系统「文件」App 外部目录（如 `iCloud Drive/记账备份`，无需 CloudKit 权限）自动快照轮转，叠加一键手动导出/恢复与全量 CSV/JSON 导出，彻底防 7 天重签丢数据。

### 2.2 非目标（Non-Goals）
- **不做商业化与上架适配**：不含 StoreKit 内购、广告、账号注册登录墙、App Store 审核运营模块。
- **不做泛生活杂烩**：不做待办（To-do）、心情手账、社区动态、打卡任务体系。
- **不做实时行情对接**：股票/基金等投资账户仅支持手动更新余额或记入盈亏流水，不接第三方行情 API。
- **不做跨端客户端**：仅做原生 iOS（iPhone 优先）；不建安卓/Web 前端，不在 V1 自建服务端。
- **不做依赖 App Groups 的跨进程 Widget Extension**：因免费 Personal Team 禁用 App Groups，V1 不做需要跨进程读库的桌面小组件（后续若有付费开发者账号再行扩展）。

### 2.3 反目标（Anti-Goals：即便跑通也算失败的情况）
- 使用 `Double`/`Float` 存储或累加金额导致分位精度漂移。
- 信用卡还款、微信提现、零钱通申赎被误算为“消费支出”或“新增收入”。
- 部分退款被记成“额外收入”，导致分类支出虚高、月度报表失真。
- 数据库迁移或 7 天重签重装导致历史账本丢失，且无自动快照可回滚。
- 首页或记账页堆满专业会计术语（如“借方/贷方/科目余额表”），破坏日常随手记账的轻快感。

---

## 3. 硬约束与运行环境

| 维度 | 约束明细 |
| :--- | :--- |
| **最低系统与工具链** | 部署目标 **iOS 26.0**；开发环境 macOS 27.0.1 + Xcode 27.2（iOS 27.2 SDK，Swift 6）。 |
| **开发者账号限制** | 免费 **Apple Personal Team**：**禁用 CloudKit/iCloud 容器、禁用 App Groups、禁用 APNs 推送、每 7 天证书过期需重签**。所有 V1~V3 核心功能不得依赖付费 Entitlement。 |
| **隐私边界** | 默认 100% 本地离线运行，零遥测、零强制登录。任何外部 LLM API（BYOK）必须显式手动开启、Key 存系统 Keychain，且发送前仅提交脱敏解析文本。 |
| **货币与精度** | 默认币种 `CNY`（模型预留 ISO 4217 `currency_code` 字段）；所有金额统一以最小货币单位整数 `Int64`（人民币为“分”）存储，展示层通过 `Decimal` 格式化。 |
| **开源依赖原则** | 遵循成熟方案优先、最小依赖：SPM 引入 `GRDB.swift`（SQLite）、`SwiftCSV`（CSV）、`CoreXLSX`（XLSX）、`SSZipArchive`（支持密码解压微信/支付宝账单 ZIP）；其余优先 Apple 原生框架（`SwiftUI`、`Swift Charts`、`Vision`、`PDFKit`、`AppIntents`、`CryptoKit`、可选端侧 `FoundationModels`）。 |

---

## 4. 方案对比与选型结论

| 方案 | 核心思路 | 权衡与结论 |
| :--- | :--- | :--- |
| **方案 1（已选定）** | **GRDB (SQLite) + 准复式结构模型 + 插件化导入/同步** | 前台保持 6 类直觉操作，底层用主表+拆单+关联+Outbox 保证算账严密；复杂 SQL 聚合快、迁移可控，不受免费账号限制，最契合 A+B+C+共享预留。 |
| 方案 2（弃用） | 纯 SwiftData + 轻量流水模型 | 免费账号吃不到 SwiftData 自动 CloudKit 同步，且原生不支持 `CKShare` 多人共享；拆单、退款冲抵、批量去重导入与跨月聚合查询在 `#Predicate` 下受限且迁移风险高。 |
| 方案 3（弃用） | GRDB + 严格 Beancount 双边复式分录 | 数学最严密，但“借贷平衡分录 ↔ 咔皮式日常编辑”双向翻译层极重，MVP 周期长，且日常微调单笔退款/分类时容易破坏平衡感。 |

---

## 5. 领域模型与核心账务语义

本节定义所有财务计算的**单一事实来源（Single Source of Truth）**，保证账目、资产、预算与报表完全自洽。

### 5.1 账户体系（Accounts）
账户类型（`account_type`）：
- `cash`（现金）
- `debit_card`（借记卡 / 工资卡）
- `digital_wallet`（微信零钱 / 支付宝余额等）
- `credit_card`（信用卡 / 花呗 / 白条等信用账户）
- `housing_fund`（公积金账户）
- `receivable`（系统内置「待报销/应收」虚拟资产账户，用于承接未核销的报销与 AA 垫付款）
- `investment_manual`（手动估值资产账户，如定期存款/基金持仓）

**净资产与事件溯源公式（裁定）**：
$$\text{账户当前余额} = \text{initial\_balance\_minor} + \sum \text{该账户所有未软删除交易的净资金流}$$
$$\text{账本净资产} = \sum_{\text{includeInNetWorth=true}} \text{账户当前余额}$$
- 所有账户余额严格由 `initial_balance_minor` + 交易流水确定性算出（不做原地覆盖式的可变余额检查点），确保多端 LWW 同步后余额必然收敛，且历史任意日期净资产曲线可精准还原。
- 资产类账户余额通常 $\ge 0$；信用卡等负债类账户消费使余额向负方向变化（例如欠款 ¥1,200 存为 `-120000` 分，还款 ¥1,200 后归 `0`），使净资产公式统一无需按正负号分支。
- **信用卡专有属性**：`credit_limit_minor`（额度）、`statement_day`（账单日 1~28）、`repayment_rule_type`（固定还款日 `fixed_day` 1~28，或账单日后顺延天数 `days_after_statement`）。据此实时计算：
  - **本期已出账单待还**与**下期未出账单金额**；
  - **今日消费可享免息期天数**与**最近还款日倒计时**。

### 5.2 七类交易事件语义（Transactions）

| `kind` | 资金流向 | 对统计报表的影响 | 特殊规则 |
| :--- | :--- | :--- | :--- |
| `expense`（支出） | `account_id` 扣减 `amount_minor` | 计入支出与预算（见下方退款与报销扣减规则） | 支持 **拆单**：若存在 `transaction_splits` 子记录，则按子记录的分类、金额与子项待报销金额统计，且强校验 `SUM(splits.amount_minor) == amount_minor`、`reimbursable_minor == SUM(splits.reimbursable_minor)`。 |
| `income`（收入） | `account_id` 增加 `amount_minor` | 计入收入 | 常规收入；若由工资条生成，带 `salary_record_id`。 |
| `transfer`（转账/还款） | `account_id` 扣减 `amount_minor + fee_minor`，`counterparty_account_id` 增加 `amount_minor` | **不计入总支出与总收入**；若 `fee_minor > 0`，手续费单独计入“手续费”支出统计 | 涵盖银行卡转零钱、零钱提现、信用卡还款、理财申赎。 |
| `refund`（退款冲抵） | `account_id` 增加 `amount_minor`，关联 `parent_transaction_id`（必须指向一笔 `expense`，可选关联具体 `parent_split_id`） | **绝不计为收入**；用于冲减对应分类与总支出的**净支出** | 支持同一笔消费多次部分退款；若累计退款超过原支出金额，UI 弹出警告并需显式确认（覆盖运费险/补偿金等偶发超退场景）。 |
| `reimbursement_settlement`（报销/AA 核销） | 资金进 `account_id` 增加 `amount_minor`，同时系统自动扣减 `receivable` 账户余额 `amount_minor`，通过 `reimbursement_links` 关联一笔或多笔待报销原支出 | **不计为收入**，仅把“应收资产”转为“现金/银行卡资产” | 见下方 5.3 报销与 AA 规则。 |
| `salary_credit`（工资条关联入账） | 由 `salary_records` 原子生成：实发金额进 `salary_account_id`；若配置了公积金账户，个人+公司公积金合计进 `housing_fund_account_id` | 报表区分**「可支配现金收入」**（实发工资）与**「总薪酬收入」**（含公积金），默认预算与日常结余以可支配现金收入为准 | 编辑或删除工资条时，级联更新/软删除关联的入账交易，保持完全一致。 |
| `balance_adjustment`（余额校准 / 投资估值） | `account_id` 按有符号差额 `delta_minor`（存 `amount_minor` + 方向或有符号值，统一记为 `signed_delta_minor`）调整余额 | **不计入月度消费支出、收入与预算**，直接反映在账户余额与净资产 | 附 `adjustment_subtype`: `calibration`（日常对账校准）或 `valuation_change`（`investment_manual` 资产浮动盈亏，可在资产页单独展示投资收益曲线）。 |

### 5.3 拆单、退款跨月与报销/AA 组合核算细则（实现裁定）
> 以下规则解决拆单、退款、AA/报销叠加时的全部边界情况：

1. **跨月退款口径**：
   - 原支出详情页始终展示：`原价 - 累计退款 = 净实付`。
   - 月度汇总报表默认采用 **「按发生月冲减当月净支出」**（与银行/支付宝真实月度现金流对齐），同时在报表页提供开关切换为 **「归属原消费月重算」**（按原交易日期扣减，适合严格复盘某月消费）。
2. **拆单 + 报销/AA 组合**：
   - 拆单记录的每一条 `transaction_splits` 均可独立填写 `reimbursable_minor`（例如同单支付 ¥800，拆分为“出差酒店 ¥600（待报销 ¥600）”+“个人买水 ¥200（待报销 ¥0）”），主交易 `reimbursable_minor` 始终等于子项之和。
   - 记账瞬间：付款账户扣 ¥800，系统「待报销/应收」账户自动增加 ¥600（净资产只减少 ¥200），**个人净支出立即只统计 ¥200**。
3. **带报销/AA 支出的退款分配**：
   - 若一笔存在未核销待报销额（`pending_reimbursable > 0`）的支出收到 `refund`：退款单新增字段 `refund_reimbursable_offset_minor`（默认优先冲减未核销的 `pending_reimbursable`，同步减少 `receivable` 账户余额；剩余部分再冲减个人净支出）。若同时存在个人承担部分与待报销部分，退款弹窗允许用户手动调整两部分冲减额。
4. **报销核销与未收回放弃（Write-off）**：
   - 正常收款核销：支持单笔部分核销或一笔打款合并核销多笔垫付，状态由 `pending` → `partial` → `settled`。
   - 少收/拒报放弃核销：提供「剩余部分转为个人支出」操作，记录一笔 `written_off_minor`（或标记 `reimbursement_status = written_off` 并记录 `written_off_at`），同步扣减 `receivable` 账户余额并将未收回部分计入个人净支出（默认按核销放弃发生月计入，并遵循报表跨月口径开关）。

### 5.4 工资条模型（Salary Profiles & Records）
- **工资模板（`salary_profiles`）**：记录常规月薪配置——发薪日（1~28，遇节假日可手动调整入账日）、默认入账工资卡、默认公积金账户、税前基薪、固定津贴、五险一金个人缴纳明细（养老/医疗/失业/公积金）与公司公积金缴纳额、常规个税预估。
- **月度工资条（`salary_records`）**：每到发薪日，首页展示轻量「确认本月工资条」卡片（支持修改当月绩效/奖金/实际个税后一键入账），计算并留存：
  - `gross_minor`（税前应发 = 基薪 + 奖金 + 津贴）
  - `tax_minor`（个税）
  - `social_security_minor`（养老+医疗+失业等个人社保合计，可存 JSON 分项）
  - `housing_fund_personal_minor`（个人公积金）与 `housing_fund_company_minor`（公司公积金）
  - `other_deduction_minor`（其他扣款）
  - `net_pay_minor`（实发到手 = 税前 − 个税 − 社保 − 个人公积金 − 其他扣款）
- **年度税务与薪酬视图**：直接聚合 `salary_records`，无需额外记账即可查看全年税前总包、累计个税、累计公积金入账与实际到手现金流。

---

## 6. 数据库 Schema 与情侣共享预留架构

### 6.1 存储引擎、迁移安全与双层防丢快照（实现裁定）
- 使用 `GRDB.swift` 的 `DatabasePool`（启用 SQLite `WAL` 模式 + 外键约束 `PRAGMA foreign_keys = ON`）。
- **第一层（容器内迁移回滚快照）**：每次 `DatabaseMigrator` 检测到存在未执行的新迁移前，自动通过 SQLite 在线备份 API 拷贝至 `Application Support/Backups/pre-migration-<version>-<timestamp>.sqlite`（保留最近 5 份），防止迁移失败损坏账本。
- **第二层（防 7 天重签/重装外部自动快照）**：因免费签名重装或容器重置会清空 `Application Support`，一期直接支持用户通过 `UIDocumentPicker` 选择并授权一个外部目录（推荐 `iCloud Drive/记账备份`，**使用标准 Security-Scoped Bookmark + `NSFileCoordinator`，不需要 CloudKit 或 App Groups 权限**）：
  - App 切入后台且距上次备份存在新写入时，自动导出带 SHA-256 校验清单的 `.jizhangbackup` 快照，按时间戳轮转保留最近 10 份；
  - 若外部目录 Bookmark 失效，首页顶部提示重新授权；同时保留手动一键导出/恢复与 6 天重签备份提醒作为兜底。

### 6.2 账本隔离边界与通用同步元数据（已确认 1A：独立账本隔离）
**实体同步归属明确划分**，避免共享账本泄露个人隐私：
- **账本级可同步实体**（随 `ledger_id` 同步至共享账本成员）：
  `ledgers`、`ledger_members`、`accounts`（共享账本内仅含该账本独立的共享/虚拟账户，如“共同生活费”“男方出/女方出”，每个账本各自拥有独立的系统 `receivable` 虚拟账户）、`categories`、`transactions`、`transaction_splits`、`reimbursement_links`、`budgets`、`recurring_rules`。
- **严格个人/本机私有实体**（仅归属个人账本或本机，**绝不写入共享账本 `sync_outbox`**）：
  `salary_profiles`、`salary_records`、`import_batches`、`merchant_category_rules`、`sync_cursors`、`sync_conflicts`。

所有账本级可同步实体表均内置以下元数据字段：
- `id: TEXT PRIMARY KEY`（UUID 字符串，跨设备无主键冲突）
- `ledger_id: TEXT NOT NULL`（所属账本 ID；V1 默认创建个人主账本，并支持新建本地账本或预留共享类型账本）
- `created_by: TEXT NOT NULL`（创建成员 UUID；V1 对应本机生成的默认用户 Profile）
- `updated_by: TEXT NOT NULL`（最后修改成员 UUID）
- `created_at: INTEGER NOT NULL`（UTC 毫秒时间戳）
- `updated_at: INTEGER NOT NULL`（UTC 毫秒时间戳）
- `deleted_at: INTEGER NULL`（软删除时间戳，同步依赖 Tombstone，不直接物理删行）
- `sync_version: INTEGER NOT NULL DEFAULT 0`（递增版本号，供冲突检测）

### 6.3 核心数据表清单
1. `ledgers`：账本元信息（名称、图标、默认币种、类型 `personal | shared_reserved`、归属人）。
2. `ledger_members`：账本成员表（`ledger_id`, `member_id`, `display_name`, `role: owner | editor | viewer`, `joined_at`），为情侣双方归属与共享账本分摊统计预留。
3. `accounts`：账户表（`ledger_id` 隔离，含类型、币种、`initial_balance_minor`、是否计入净资产、信用卡额度/账单日/还款规则、归档状态、排序；当前余额由初始余额 + 未删除交易汇总视图实时计算）。
4. `categories`：一/二级分类表（`parent_id`、名称、SF Symbol 图标、颜色 token、收支方向、排序、系统预置标记）。
5. `transactions`：主交易表（`kind`、`amount_minor`、`signed_delta_minor`（用于 `balance_adjustment`）、`adjustment_subtype`、`fee_minor`、`currency_code`、`occurred_at`、`account_id`、`counterparty_account_id`、`category_id`、`merchant`、`note`、`tags_json`、`parent_transaction_id`、`parent_split_id`、`refund_reimbursable_offset_minor`、`reimbursable_minor`、`reimbursed_minor`、`written_off_minor`、`written_off_at`、`reimbursement_status`、`salary_record_id`、`import_batch_id`、`external_source`、`external_tx_id`、`dedup_fingerprint`、`is_split`）。
6. `transaction_splits`：拆单明细表（`transaction_id`、`category_id`、`amount_minor`、`reimbursable_minor`、`note`）。
7. `reimbursement_links`：多对多报销核销关联表（`settlement_transaction_id`、`expense_transaction_id`、`settled_minor`），支持“一笔公司报销打款同时核销 5 笔差旅垫付”。
8. `salary_profiles` & `salary_records`：个人工资模板与月度工资条表（仅限个人账本，不同步至共享账本）。
9. `budgets`：预算表（账本级总预算或分类预算、周期 `monthly | yearly`、上限金额、生效年月）。
10. `recurring_rules`：周期规则表（订阅/房租/固定支出/自动发薪提醒：周期、下次触发日、金额、账户、分类、是否自动记账或仅提醒）。
11. `import_batches`：本机账单导入批次表（来源平台、文件名、时间区间、新增条数、跳过重复条数、批次状态，支持**整批一键撤销**）。
12. `merchant_category_rules`：本机商户智能归类学习表（关键词/正则 → 目标分类与默认账户、命中次数、用户手工修正权重）。
13. `sync_outbox` & `sync_cursors` & `sync_conflicts`：本地变更队列（Outbox，仅记录账本级可同步实体的变更）、各账本拉取游标与冲突留档表。

### 6.4 情侣共享同步协议设计（`SyncEngineProtocol`）
- **事务级 Outbox 写入**：任何仓库层的增删改操作，都在同一个 GRDB `dbPool.write` 事务内同步写入业务表和 `sync_outbox`，保证绝不漏发变更。
- **协议抽象**：
  ```swift
  protocol SyncAdapter: Sendable {
      var adapterID: String { get }
      func push(ledgerID: UUID, changes: [OutboxChange]) async throws -> SyncPushResult
      func pull(ledgerID: UUID, since cursor: String?) async throws -> SyncPullResult
  }
  ```
- **冲突策略**：记录级 Last-Write-Wins（按 `updated_at` 比较，毫秒相同时按 `updated_by` 词典序确定性决胜），同时将被覆盖版本快照写入 `sync_conflicts` 供用户事后查看恢复，避免静默丢账。
- **演进路径**：
  - **V1~V3 自用阶段**：默认挂载 `LocalOnlySyncAdapter`（零网络请求）+ `FileSnapshotBackupService`（导出含 SQLite 快照、JSON 全量明文与 SHA-256 校验清单的 `.jizhangbackup` 包至「文件」App / iCloud Drive）。
  - **未来开启情侣共享**：无付费开发者账号时，仅需实现一个 `SupabaseSyncAdapter`（利用 Supabase 免费 Postgres + Auth + RLS 按 `ledger_id` 隔离两人权限）并注入 `SyncCoordinator`；若以后开通付费账号，也可实现 `CloudKitSyncAdapter`（`CKSyncEngine` + `CKShare`）。业务层与 UI 层零改动。

---

## 7. 导入管线、自动化与端侧智能（二期核心）

### 7.1 统一账单导入管线（`ImportPipeline`）
四步流水线：**解包与编码探测 → 适配器解析 → 清洗/去重/归一化 → 预览确认与可撤销入库**。

1. **多源适配器（`BillParser` 协议）**：
   - **微信支付**：支持直接选择微信导出的加密 `.zip`（通过 `SSZipArchive` 弹窗输密码解压）或 `.xlsx`（`CoreXLSX`）/ `.csv`（`SwiftCSV`），自动跳过顶部说明行，定位表头。
   - **支付宝**：支持 `.zip` / `.csv`，自动探测 `GB18030 (GBK)` 与 `UTF-8 BOM` 编码，跳过顶部/尾部汇总注脚行。
   - **银行卡流水（已确认：建行优先 + 通用映射兜底）**：
     - 优先精做**中国建设银行（CCB）**储蓄卡流水与信用卡账单的 CSV/XLSX/PDF（`PDFKit` 文本抽取）解析模板，以及 **95533 建行动账短信**高精度正则规则（实现时优先以脱敏样本校验，避免盲猜表头）；
     - 其余银行统一通过内置**通用列映射导入向导**（用户选定任意 CSV/XLSX 后指认“日期/金额/收支方向/对手方/摘要”列并保存为自定义模板）覆盖，不盲写冷门银行硬编码模板。
2. **两级幂等去重**：
   - **强去重**：存在平台交易单号时，以 `(external_source, external_tx_id)` 唯一索引直接判定重复并自动跳过。
   - **弱去重（跨渠道与无单号银行流水）**：计算指纹 `SHA256(date_minute | amount_minor | direction | normalized_merchant)`；若与 5 分钟内已有手动/短信/OCR 记录金额与方向匹配，标记为「疑似重复（默认勾选跳过，用户可手动改选保留）」。
3. **自动清洗与归类**：
   - 自动识别**内部资金流转**（如“零钱提现”“余额宝转入”“信用卡还款”“财付通充值”），默认转为 `transfer` 并匹配对应账户，杜绝虚增支出。
   - 自动识别退款单（支付宝/微信“退款成功”行），按商户名与时间窗口自动推荐关联原 `expense` 记录。
   - 调用 `merchant_category_rules` 自动填充分类，用户在预览页修正某商户分类后，自动沉淀为新规则。

### 7.2 iOS 原生自动化（`AppIntents`，无需 App Groups）
所有 Intent 均在**主 App 进程内**注册执行，完全兼容免费 Personal Team 签名：
1. **`QuickAddTransactionIntent`**：供快捷指令、Siri、**Apple Pay 钱包「交易」个人自动化**调用，接收 `amount`、`merchant`、`accountName`、`note`，按本地规则自动匹配分类写入数据库，并返回中文确认播报/横幅。
2. **`ParseBankSMSIntent`**：配合 iOS 快捷指令「收到特定关键词短信」触发器，接收银行动账短信全文，通过本地正则规则库提取银行、尾号、金额、收支方向、商户与余额，自动匹配对应银行卡账户入账或进入「待确认收件箱」。
3. **`ParsePaymentScreenshotIntent`**：配合 iPhone **轻点背面（Back Tap）** 或 **操作按钮（Action Button）** 截屏快捷指令，传入截屏图片 → 在 App 内调用 `Vision`（`VNRecognizeTextRequest`，简体中文 + 英文高精度本地 OCR）→ 走解析引擎提取金额、时间、商户、支付方式 → 直接入账或唤起预填确认页。
4. **内置配置向导**：在「设置 → 自动化」中提供分步图文引导与一键添加预设快捷指令模板，降低配置门槛。

### 7.3 分层智能解析（隐私与成本可控）
- **Tier 1（默认，100% 离线）**：`Vision` 本地 OCR + 结构化正则/版面规则库 + `merchant_category_rules` 本地历史商户匹配。覆盖 85% 以上高频标准场景。
- **Tier 2（可选增强，显式开关）**：
  - **端侧系统模型**：在支持 Apple Intelligence 的 iOS 26+ 设备/区域上，优先调用系统 `FoundationModels` 做本地自然语言拆句（如“早饭15奶茶22”）与非标截图结构化提取，数据不出设备。
  - **BYOK（自带 API Key）**：支持用户填入自定义 OpenAI 兼容接口（如 DeepSeek / Gemini / 本地 Ollama 局域网地址）与 Key（存 Keychain），仅在 Tier 1 置信度不足或用户主动触发“一句话多笔记账”时调用。

---

## 8. 界面信息架构与交互体验

延续咔皮的轻快与现代 iOS 26 原生质感（适配 Liquid Glass 视觉规范），底部 4 Tab 极简布局：

1. **明细（Ledger）**
   - 顶部月度卡片：本月净支出 / 可支配收入 / 预算消耗进度条（对比时间进度）；若到发薪日且本月未录工资条，顶部展示轻量「录入本月工资条」提醒条；若有未确认的自动导入/短信草稿，展示「待确认收件箱」角标。
   - 按日分组的卡片流水列表：清晰角标区分「已拆单」「已部分退款（显示净实付）」「待报销/AA」「转账」「工资」。
   - 左滑/长按快捷操作：快速发起退款冲抵、标记/核销报销、拆单、删除。
   - 右下角悬浮 `+` 按钮（设置中支持「启动 App 直接弹记账键盘」开关）。
2. **资产（Assets）**
   - 顶部净资产卡片：总资产 / 总负债 / 净资产；待报销应收款单独高亮（点击一键核销）。
   - 分组账户卡片：借记卡与工资卡、微信/支付宝、**信用卡（直接展示本期已出账单、未出账单、剩余免息天数与还款倒计时）**、公积金账户、手动投资账户。
   - 快捷入口：账户间转账/还款、余额校准、发薪日工资条录入。
3. **洞察（Insights）**
   - 一期：月/年收支趋势柱状/折线图（`Swift Charts`）、分类净支出占比、日历热力视图、预算消耗节奏仪表盘、年度薪酬与税费汇总。
   - 三期增强：周期订阅与固定支出雷达（下月待扣款清单与提醒）、异常高额消费与同比波动复盘卡片。
4. **我的（Tools & Settings）**
   - 账本管理（个人账本切换 + 预留「共享账本（同步接口就绪）」状态页）。
   - 账单导入中心（微信/支付宝/银行卡导入 + 历史导入批次查看与撤销 + 商户归类规则管理）。
   - 自动化中心（Apple Pay / 银行短信 / 轻点背面截屏快捷指令向导 + BYOK/端侧 AI 设置）。
   - 数据安全中心（一键备份快照到「文件」App、一键预览恢复、全量 CSV/JSON 导出、7 天重签备份提醒）。

**极速记账弹窗（Quick Entry Sheet）**：
- 顶部 6 种日常模式切换（支出 / 收入 / 转账 / 退款 / 报销 / 发薪），默认「支出」（第 7 类 `balance_adjustment` 从「资产」页的余额校准/投资估值入口触发，不占日常快记入口）。
- 分类网格按时间段智能前置常用分类（早晨前置早餐/通勤，午晚前置餐饮）。
- 底部自定义计算器键盘（支持 `15+22-5` 实时算式、`完成`、`再记一笔`）+ 轻量触感反馈。
- 一键展开进阶条：账户选择、拆单添加子项、填写 AA/待报销金额、关联原账单退款、标签与备注。

---

## 9. 分期交付路线

### 第一期（MVP：核心可天天自用闭环）
- Xcode 工程与模块化 Swift Package（`LedgerCore` 纯领域/数据库层 + App UI 层）搭建。
- GRDB 完整 Schema（含所有情侣共享预留字段与 `sync_outbox`）+ 迁移前自动快照机制。
- 账户管理（含信用卡账单周期/免息期计算、公积金、待报销虚拟账户）。
- 7 类交易完整闭环：极速手记、多分类拆单（含子项报销）、多次部分退款冲抵（含待报销退款分配）、AA/报销挂账与多笔核销及未收回转个人支出、月度工资条模板与一键入账、余额校准/手动投资估值调整。
- 核心页面（明细、资产、基础洞察图表与预算进度、设置）+ **「文件」App 外部目录自动快照轮转（Security-Scoped Bookmark）、一键备份/恢复与全量 CSV/JSON 导出**。
- 完整单元测试覆盖：金额精度、事件溯源余额收敛、拆单+报销+退款组合边界、报销核销与放弃对净资产影响、工资条拆分、信用卡免息期计算、Outbox 写入（含私有表排除）与迁移回滚。

### 第二期（零摩擦导入与自动化）
- 微信（加密 ZIP/XLSX/CSV）、支付宝（ZIP/CSV 自动编解码）、**中国建设银行（CSV/XLSX/PDF）**与通用 CSV/XLSX 列映射导入管线，含两级去重、内部转账识别、退款自动推荐关联、商户规则学习与整批撤销。
- 主 App 内 `AppIntents`：`QuickAddTransactionIntent`（Apple Pay）、`ParseBankSMSIntent`（建行 95533 优先 + 可扩展短信规则）、`ParsePaymentScreenshotIntent`（`Vision` 本地 OCR + 轻点背面）。
- 可选 Tier 2 解析（端侧 `FoundationModels` / BYOK Keychain 配置）与内置快捷指令配置向导。

### 第三期（消费洞察与共享接口验证）
- 周期订阅自动识别与固定账单提醒雷达、消费异常与月度/年度复盘卡片。
- `SyncEngineProtocol` 双向同步状态机与冲突处理实现，通过本地 Mock 双设备集成测试验证「新增/编辑/软删除/冲突留档」全链路契约，确保随时可插拔接入 Supabase 或 CloudKit。

---

## 10. 留给实现者自行决定的部分（Left to Builder）
- 工程组织方式（如纯 `.xcodeproj` 还是本地 Swift Package `LedgerCore` + iOS App Target 拆分；推荐后者便于纯命令行 `swift test` 快速跑通账务单元测试）。
- 具体视觉配色 token、圆角与间距数值、SF Symbols 默认分类图标映射表、SwiftUI 过渡动画曲线。
- 银行短信与支付截屏正则规则库的具体文件组织（如内置 JSON 规则表便于热更新与单测）。
- 单元测试所需的脱敏样本账单夹具构造方式。
