# 移动端备份同步协议（v1.8 快照 + v2.1 合并）

> 当前代码实现：v1.8 完整快照兼容 + v2.1 合并，见第 1–16 节。
> v2.1 已支持稳定 ID、平台来源、字段级合并、冲突选择、墓碑和自动合并；桌面端 v2.9 已写入同一套 `schemaVersion: 2` 交换格式。
> 对应实现：`Record-iOS/Features/Settings/SyncFolderService.swift`、`SyncV2Merge.swift`、`SyncConflictView.swift`、`AutoSyncCoordinator.swift`、`DesktopSnapshot.swift`
> 适用版本：iOS App JSON 快照 + 固定状态文件 + 桌面 `.db` 导入
> 最后更新：2026-12-08

## 1. 传输方式

iOS 端不经过业务后端，也不调用任何远端记账服务。

1. 用户在 App 内通过系统文件选择器选择一个文件夹。
2. App 保存该文件夹的 security-scoped bookmark。
3. 每次备份在该文件夹写入一个 JSON 快照文件。
4. 如果该文件夹位于 iCloud Drive，文件由 Apple iCloud 在登录同一 Apple ID 的设备之间同步；如果用户选择“我的 iPhone”或其他文件提供商，则不会跨设备同步。
5. App 不上传数据库文件，不建立 HTTP/WebSocket 连接。
6. 当前未配置 `CloudKitContainerIdentifier`，主 SwiftData 不走 CloudKit 自动同步。

因此“云端备份”准确含义是：**用户选择的文件目录 + iCloud Drive 的系统同步**，不是自建云服务。

## 2. 文件命名与生命周期

```
record-backup-yyyyMMdd-HHmmss-<deviceID>.json
.record-state-<deviceID>.json
record-pending-bills.json
record-merchant-categories.json
record-scene-profiles.json
record-scene-profile-samples.json
record-scene-records.json
```

- `record-backup-*.json`：版本快照，参与列表展示和恢复，最多保留最近 5 份；新版本文件名带设备 ID，同设备同秒再追加 `-n`，避免跨设备覆盖。
- `.record-state-<deviceID>.json`：每台设备固定状态文件，隐藏保存在同步目录，随备份覆盖更新，只保留最新一份；不进入版本列表，自动合并优先读取。
- `record-pending-bills.json`：待确认账单同步文件，固定文件名，不参与版本裁剪。
- `record-merchant-categories.json`：自动学习商户分类映射同步文件，固定文件名，不参与版本裁剪。
- `record-scene-profiles.json`：用户自建场景识别策略同步文件，固定文件名，不参与版本裁剪。
- `record-scene-profile-samples.json`：场景识别样本同步文件，固定文件名，不参与版本裁剪。
- `record-scene-records.json`：未处理场景识别记录**元数据**同步文件，固定文件名，不参与版本裁剪；不包含图片/录屏媒体，已处理记录只留本机。
- 五个固定名字文件都不是版本快照，不进入 `record-backup-*` 的恢复流程。
- 编码：UTF-8
- 内容：格式化 JSON（`.prettyPrinted`、`.sortedKeys`）
- 日期：ISO 8601（`JSONEncoder.dateEncodingStrategy = .iso8601`）
- 目录内只保留最近 **5 份** iOS JSON 快照；桌面版 `.db` 不参与该裁剪。
- 自动备份：
  - 设置中开启“自动备份”后生效；
  - App 回到前台时检查；
  - 距上次备份超过 **300 秒**才写入；
  - 不保证 App 被系统杀死或未回到前台时自动备份。
- 同步前备份：手动或自动合并开始前，无条件先写一份本机版本快照和固定状态文件；自动合并每个同步周期只写一次。备份失败会中止本次同步。

### 2.1 写入与读取时机

- 五个固定名字同步文件是**变更即写**：本地数据修改后立即写本地文件，并写入同步文件夹。
- 读取不是文件监听：只在 App 冷启动、从后台回到前台时调用 `syncWithCloud()`，读取远端文件并做合并。
- 没有 `NSFilePresenter`、`NSMetadataQuery` 或定时轮询；其他设备刚写入的变更，当前 App 不会立刻看到。
- iCloud Drive 的下载/上传由系统异步完成；本地 `Data(contentsOf:)` 读到的是当前可用的文件版本。
- `.record-state-<deviceID>.json` 随手动/自动/同步前备份写入，是 v2 合并的固定状态文件；每个设备只写自己的文件并覆盖旧状态，不覆盖其他设备。
- 设置“自动合并”后，App 回到前台只比较修改时间最新的一个其他设备状态文件并合并；有冲突时弹出逐字段选择。
- 版本快照是另一套机制：手动备份、开启自动备份后前台按 300 秒间隔写入，或每次合并开始前的 pre-sync 备份；读取可进入备份列表选择合并或覆盖恢复。

## 3. JSON 顶层结构

```json
{
  "schemaVersion": 2,
  "deviceID": "UUID",
  "platform": "ios",
  "createdAt": "2026-11-22T08:26:00Z",
  "device": "iPhone",
  "hardware": {
    "identifier": "iPhone17,1",
    "name": "iPhone 16 Pro"
  },
  "records": [],
  "categories": [],
  "customBanks": [],
  "deposits": [],
  "salaries": [],
  "bonuses": [],
  "budgets": [],
  "budgetSettings": {
    "cycleEnabled": true,
    "startDay": 26,
    "endDay": 25,
    "incomeMode": "current"
  },
  "payrollSettings": {
    "salaryTaxMonthMode": "current",
    "includePayroll": true
  },
  "sceneProfiles": [],
  "sceneSamples": {},
  "tombstones": []
}
```

### 3.1 顶层字段

| 字段 | 类型 | 必填 | 说明 |
|---|---|---:|---|
| `schemaVersion` | int | 否 | v2 为 `2`；缺失按 v1 处理 |
| `deviceID` | string | 否 | 设备稳定 ID，用于状态文件和 Base 隔离 |
| `platform` | string | 否 | 快照来源平台：`ios` / `desktop`；缺失按 `ios` |
| `createdAt` | ISO8601 字符串 | 是 | 快照创建时间 |
| `device` | string | 是 | 来源设备显示名，见第 7 节 |
| `hardware` | `HardwareDTO` | 否 | 硬件标识与型号名；旧快照可以没有，见第 7 节 |
| `records` | `RecordDTO[]` | 是 | 账单 |
| `categories` | `CategoryDTO[]` | 是 | 分类/子分类配置 |
| `customBanks` | `BankDTO[]` | 否 | 手动添加的银行；内置银行不上传，旧快照可以没有 |
| `deposits` | `DepositDTO[]` | 是 | 存款 |
| `salaries` | `SalaryDTO[]` | 是 | 工资 |
| `bonuses` | `BonusDTO[]` | 是 | 年终奖 |
| `budgets` | `BudgetDTO[]` | 是 | 预算项 |
| `budgetSettings` | `BudgetSettingsDTO` | 否 | 预算周期/收入口径；老快照可以没有 |
| `payrollSettings` | `PayrollSettingsDTO` | 否 | 工资算税配置与总览开关；老快照可以没有 |
| `sceneProfiles` | `SceneRecognitionProfile[]` | 否 | 用户自建场景策略；公共远端策略不写入；老快照可以没有 |
| `sceneSamples` | `map<UUID, SceneStoredSample>` | 否 | 场景识别样本；老快照可以没有 |
| `tombstones` | `TombstoneDTO[]` | 否 | v2 删除墓碑；老快照可以没有 |

`record-pending-bills.json`、`record-merchant-categories.json`、`record-scene-profiles.json`、`record-scene-profile-samples.json`、`record-scene-records.json` 是独立文件，不在这份版本快照的顶层字段中；详见第 11、12、13 节。

当前 v2 快照写入 `schemaVersion: 2`；v1 快照缺少该字段时按 v1 兼容读取，恢复仍按整库覆盖处理。

### 3.2 v2 实体通用字段

v2 快照中的账单、分类、银行、存款、工资、年终奖、预算对象均带有：

| 字段 | 类型 | 说明 |
|---|---|---|
| `syncID` | UUID | 跨设备稳定 ID；字符串统一大写 |
| `updatedAt` | ISO8601 | 最后修改时间 |
| `deletedAt` | ISO8601/null | 保留的删除时间；删除主要使用顶层墓碑 |
| `originPlatform` | string | 创建来源：`ios` / `desktop`，合并时保留 |

v1 快照没有这些字段；恢复时会生成稳定 ID，并按 `ios` 记录来源。新 iOS 快照的存款同时写 `bankSyncID`，桌面端优先按银行 ID 关联；旧快照缺少该字段时才使用 `bankName` 兼容。

## 4. 数据对象

### 4.1 HardwareDTO

```json
{
  "identifier": "iPhone17,1",
  "name": "iPhone 16 Pro"
}
```

| 字段 | 类型 | 说明 |
|---|---|---|
| `identifier` | string | 系统硬件标识，来自 `uname().machine`，如 `iPhone17,1`；模拟器为 `arm64`/`x86_64` |
| `name` | string | 型号名，App 内置映射；未知型号或模拟器会回退为标识或 `iOS Simulator` |

该对象为可选字段，不参与恢复，只用于备份来源标识和排查。

### 4.2 RecordDTO

```json
{
  "date": "2026-11-22T03:00:00Z",
  "amount": 39.0,
  "typeRaw": "expense",
  "category": "居家",
  "subCategory": "话费",
  "remark": "手机套餐",
  "countInBudget": true
}
```

| 字段 | 类型 | 说明 |
|---|---|---|
| `date` | ISO8601 | 账单日期 |
| `amount` | double | 正数金额；方向由 `typeRaw` 决定 |
| `typeRaw` | string | `expense` 或 `income` |
| `category` | string | 一级分类名称 |
| `subCategory` | string | 子分类名称 |
| `remark` | string | 备注，可为空 |
| `countInBudget` | bool | 是否计入预算 |

### 4.3 CategoryDTO

| 字段 | 类型 | 说明 |
|---|---|---|
| `name` | string | 分类名称 |
| `icon` | string | 图标短名 |
| `colorHex` | string | 颜色，不带 `#` |
| `order` | int | 排序 |
| `parentName` | string/null | 父分类；一级分类为 null |
| `isArchived` | bool | 是否归档 |
| `isSystem` | bool | 是否系统分类 |

### 4.4 DepositDTO

| 字段 | 类型 | 说明 |
|---|---|---|
| `bankSyncID` | UUID | 银行稳定 ID；新快照写入，旧快照可缺省 |
| `bankName` | string | 银行名称；旧快照或无法解析 `bankSyncID` 时兼容使用 |
| `amount` | double | 本金 |
| `startDate` | ISO8601 | 起存日 |
| `years` | double | 存期（年） |
| `rate` | double | 年利率，百分数值（如 `2.45`） |
| `interest` | double | 利息 |
| `order` | int | 排序 |

### 4.5 SalaryDTO

| 字段 | 类型 | 说明 |
|---|---|---|
| `date` | ISO8601 | 发薪日 |
| `baseSalary` | double | 基本工资 |
| `overtimePay` | double | 加班费 |
| `oneTimeBonus` | double | 一次性奖金 |
| `socialInsurance` | double | 五险一金 |
| `tax` | double | 个税 |
| `taxRate` | double | 税率百分数值 |
| `taxManual` | bool? | 是否为手动个税；缺失时保留本机值，新增记录缺省 `false` |

净收入由 App 按 `max(0, baseSalary + overtimePay + oneTimeBonus - socialInsurance - tax)` 计算，快照不存净收入。`taxManual` 与桌面端 `salary_record.taxManual` 对齐，跨端保留手动个税状态。

桌面 `.db` 导入时，账单、银行、存款、工资、年终奖、预算优先读取对应表的 `syncUuid`；旧版 `.db` 没有 `syncUuid` 时先按业务内容派生稳定身份，同一内容出现重复行时再用桌面行 `id` 派生后缀（`desktop|表名|行 id`），同一份库重复恢复不会重新生成身份。新数据使用持久 UUID，税率修正不会改变 `syncID`。

账单、工资、年终奖、预算、存款、银行严格以 `syncID` 作为身份；分类继续按「父分类 + 名称」唯一。
启动、同步或恢复后检查同内容但不同 `syncID` 的业务数据组，弹窗支持逐组保留或合并；合并会保留最新整条并给其余记录写墓碑，银行会同步存款引用。
重复审核按各实体的业务内容分组，身份仍以 `syncID` 区分；工资的税额和税率只参与展示，不参与身份匹配。

### 4.6 BonusDTO

| 字段 | 类型 | 说明 |
|---|---|---|
| `date` | ISO8601 | 发放日 |
| `bonus` | double | 税前年终奖 |
| `tax` | double | 个税 |
| `taxRate` | double | 税率百分数值 |

### 4.7 BudgetDTO

```json
{ "name": "餐饮", "amount": 3000.0 }
```

预算项在本地是独立表；快照按 `name + amount` 保存，恢复时整体替换。

### 4.8 BankDTO

```json
{ "name": "九江银行", "icon": "九", "colorHex": "1B7F79", "order": 120 }
```

`customBanks` 只包含 `Bank.isSystem == false` 的手动银行。内置银行由 App 安装/升级时在本地补齐，不写入快照；恢复时只替换自定义银行，内置银行保持不变。旧快照没有该字段时，保留本机现有自定义银行。

### 4.9 PayrollSettingsDTO

```json
{
  "salaryTaxMonthMode": "current",
  "includePayroll": true
}
```

| 字段 | 类型 | 说明 |
|---|---|---|
| `salaryTaxMonthMode` | string? | `current`（按发薪当月）或 `previous`（按发薪月的上一个归属月） |
| `includePayroll` | bool? | 是否将工资/年终奖计入总览与收入分析；缺省按 `true` |

工资日期在桌面端和移动端都表示发薪日；`previous` 模式下，1 月发薪归属上一年 12 月。读取时两个字段均为可选，缺失时保留本机当前值；未设置 `includePayroll` 时不能导出成 `true`，否则会覆盖另一端的关闭状态。

兼容旧版 iOS：旧版把 `salaryTaxMonthMode` 视为 `PayrollSettingsDTO` 的必填字段。桌面端只要输出 `payrollSettings` 对象，就必须带 `salaryTaxMonthMode`；没有 `payroll` 设置时写默认 `current`，不能只输出 `{ "includePayroll": false }`，否则旧版 iOS 解码整份快照会抛 `keyNotFound`，导致合并/恢复失败。

## 5. 预算配置的备份方式

### 5.1 本机存储

预算配置不放在 SwiftData 业务表，而是放在 `UserDefaults`：

- key：`record.budget.preferences.v1`
- value：`BudgetPreferences` 的 JSON 编码
- 字段：
  - `cycleEnabled`: 是否启用自定义开销周期
  - `startDay`: 周期开始日，1...31
  - `endDay`: 周期结束日，1...31
  - `incomeMode`: `current`（本月收入）或 `next`（下月收入）

读取时会做归一化，`startDay`/`endDay` 被限制在 1...31。

### 5.2 写入快照

`SyncSnapshot.makeData` 读取当前 `BudgetPreferences` 并写入顶层 `budgetSettings`：

```json
"budgetSettings": {
  "cycleEnabled": true,
  "startDay": 26,
  "endDay": 25,
  "incomeMode": "next"
}
```

预算项本身写入顶层 `budgets` 数组，与 `budgetSettings` 分开：

- `budgets`：预算项名称和金额
- `budgetSettings`：预算周期和收入口径；子字段均可缺失，缺失时保留本机当前值

### 5.3 恢复快照

恢复 iOS JSON 时：

1. 删除本机所有记录、分类、存款、工资、年终奖、预算项；
2. 按快照重新插入；
3. 如果快照包含 `budgetSettings`，写回 `BudgetPreferences`；
4. 如果老快照没有 `budgetSettings`，保留本机当前预算配置，不重置为默认值；
5. 保存 SwiftData。

注意：恢复是**整库覆盖，不是合并**。银行目录 `Bank` 不在快照中，恢复后会保留本机银行目录，存款通过 `bankName` 关联。

### 5.4 桌面版 `.db` 兼容

从桌面版 `.db` 导入时：

- 文件命名：`record_yyyyMMdd_HHmmss_<deviceTag>_<mode>[_n].db`，兼容旧命名；
- 预算项：读取 `budget_item` 表（`isDeleted = 0`）；
- 预算配置：读取 `app_setting` 表中 `key = 'budget'` 的 JSON，映射到：
  - `cycleEnabled`
  - `startDay`
  - `endDay`
  - `incomeMode`
- 其他数据：`record`、`deposit_record`、`salary_record`、`annual_bonus`；
- 银行：读取 `deposit_bank`，并按存款的 `bankId/bankKey` 补建本机银行目录；
- 分类：优先读取桌面版旁边的 `*.categories.json` 侧车文件；
- `latest.json`：桌面端版本提示，不导入。

完整字段映射和双向兼容规则见第 6 节。

### 5.5 工资算税配置

本机存放在 `UserDefaults`：

- key：`record.payroll.preferences.v1`
- 字段：`salaryTaxMonthMode`（`current` / `previous`）、`includePayroll`（bool）
- 与预算配置相同，写入快照顶层 `payrollSettings`；恢复时存在该字段才覆盖，缺失时保留当前配置。

工资算税使用累计预扣预缴税率表；工资日期是发薪日，算税月份由该配置决定。年终奖使用全年一次性奖金单独税率表，不受该配置影响。

`includePayroll` 当前影响账单页「本月收入」和收入分析；预算页的可用预算仍按本机工资/年终奖计算，不受该开关影响。

### 5.6 银行目录

银行目录存放于 SwiftData 的 `Bank` 表，每行有 `isSystem` 标记：

- 内置银行：`isSystem = true`，只保存在本机；安装、升级或数据修复时在本地补齐，不进入 JSON 快照。
- 手动银行：`isSystem = false`，写入快照顶层 `customBanks`；恢复时先删除本机自定义银行，再按快照重建，内置银行不动。
- 旧快照没有 `customBanks` 时保留本机自定义银行，避免旧备份覆盖本地新增银行。
- 桌面 `.db` 恢复时保留本机内置银行，只把桌面端 `deposit_bank` 中非内置银行作为自定义银行导入。

## 6. 与桌面端协议 v2.9 兼容

桌面端协议文件：`../../Record/docs/desktop-backup-sync-protocol.md`（本仓库外的桌面工程）。

### 6.1 目录与文件互认

桌面端固定使用同步根目录下的 `记账清单/` 子目录，移动端允许用户直接选择同步根目录或其中的目录。

移动端当前会扫描：

- 用户选择的目录本身；
- 用户选择目录下的 `记账清单/`；
- 用户选择目录下以 `Record备份-` 开头的子目录。

这样两种放置方式都可以互相发现：

```text
<用户选择的同步根目录>/
├── record-backup-20261122-162600-a1b2.json   移动端版本快照
├── record-pending-bills.json              待确认账单同步
├── record-merchant-categories.json        商户分类映射同步
├── record-scene-profiles.json             用户场景策略同步
├── record-scene-profile-samples.json      场景样本同步
├── record-scene-records.json              场景识别记录元数据同步
├── Record备份-20261122/                   移动端可选目录
│   └── record-backup-20261122-150000-a1b2.json
└── 记账清单/                              桌面端固定目录
    ├── latest.json
    ├── record_20261122_101500_a1b2_manual.db
    ├── record_20261122_101500_a1b2_manual.categories.json
    ├── .record-state-<deviceID>.json       桌面端 v2 固定状态
    └── record-backup-yyyyMMdd-HHmmss-<deviceID>.json 桌面端 v2 版本快照
```

互认规则：

- 移动端写 `record-backup-yyyyMMdd-HHmmss-<deviceID>.json`，桌面端扫描端支持该前缀。
- 桌面端 v2.9 同时写 `.record-state-<deviceID>.json` 和 `record-backup-*`；移动端 `loadBackups` 只列出版本快照，`.record-state-*` 由独立的 peer state 扫描用于自动合并。
- 移动端 v2 快照和桌面端 v2.9 快照统一使用 `schemaVersion: 2`；`syncID` 使用大写 UUID 字符串，平台值为 `ios`/`desktop`。
- 远端实体数组中 `deletedAt` 非空的项只按墓碑处理，不参与新增/更新；两端都按此规则过滤，避免删除项被重新插入。
- 移动端识别桌面端 `record_yyyyMMdd_HHmmss_<deviceTag>_<mode>[_n].db`，以及旧命名 `record_yyyyMMdd_HHmmss_<deviceTag>.db`。
- 桌面端 `latest.json` 是桌面端版本提示文件，移动端当前不作为版本来源，也不解析；移动端以实际 JSON/`.db` 文件列表为准。
- 桌面端 `.db` 旁的 `.categories.json` 是分类侧车文件，移动端恢复 `.db` 时会读取。
- 移动端 JSON 不写入 `latest.json`；桌面端扫描 JSON 时也不依赖 `latest.json`。
- `record-pending-bills.json` / `record-scene-records.json` 由桌面端读取为待确认兼容数据；`record-merchant-categories.json`、场景策略和样本同步到桌面本机镜像；它们都不是版本快照，也不参与 v2 主数据版本恢复。

建议用户两端选择同一个同步根目录，或桌面端使用默认的 `记账清单/`、移动端选择该 `记账清单/`。移动端不扫描同步根目录的上级目录，桌面端会扫描其上级目录，这是两端扫描范围的差异。

### 6.2 字段映射

| 移动端 JSON | 桌面端落点 | 兼容说明 |
|---|---|---|
| `records[]` | `record` | `typeRaw` 的 `expense`/`income` 对应桌面 `支出`/`收入` |
| `categories[]` | `category-custom.json` | 按 `parentName` 重建分类树 |
| `customBanks[]` | `deposit_bank` | 只同步手动银行；内置银行由移动端本地维护；`colorHex`/`order` 映射桌面颜色和排序 |
| `deposits[]` | `deposit_record` | `bankName` 关联内置银行或 `deposit_bank` 自定义银行 |
| `salaries[]` | `salary_record` | 净收入按移动端公式计算，不单独存 netPay；`taxManual` 对齐桌面手动个税标记 |
| `bonuses[]` | `annual_bonus` | 金额、个税、税率 |
| `budgets[]` | `budget_item` | 名称 + 金额 |
| `budgetSettings` | `app_setting` 的 `key = 'budget'` | 字段名与移动端一致 |
| `payrollSettings` | `app_setting` 的 `key = 'payroll'` / `overview` | `salaryTaxMonthMode`、`includePayroll`；桌面端导出、移动端读取 |
| 分类 `parentName` / `isArchived` | 移动端本地值优先 | 桌面快照不覆盖手机已设置的父分类/归档；`icon` / `colorHex` / `order` 仍三方合并 |
| 空银行名 | 跳过新增并保留本机名称 | 避免空名银行重新进入本机或覆盖已有银行 |

桌面端导入移动端 JSON 时：

- `hardware` 优先取 `hardware.name`，其次 `hardware.identifier`，最后回退 `device`；
- ISO 8601 日期映射为桌面端本地当天 00:00；
- `budgetSettings` 缺失时保留桌面端当前账期配置；
- 未知字段忽略，缺少 `hardware` 或 `budgetSettings` 不阻断恢复。

移动端导入桌面端 `.db` 时：

- 读取 `record`、`salary_record`、`annual_bonus`、`budget_item`、`deposit_bank`、`deposit_record`；
- `deposit_bank` 中的内置银行不重复导入；非内置银行作为自定义银行保留；
- 读取 `app_setting` 中 `key = 'budget'` 的 JSON，映射到 `budgetSettings`；
- 读取 `app_setting` 中 `key = 'payroll'` 的 JSON，映射到 `payrollSettings`；
- 读取 `.db` 同名的 `.categories.json` 侧车；
- 读取 `salary_record.taxManual`（旧库无此列时按 `false`）；
- 不读取 `latest.json`。

业务数据按整库覆盖；银行目录例外：内置银行保留本地，自定义银行按快照覆盖。完整恢复顺序见第 5.3 节和桌面端协议第 6 节。

### 6.3 预算配置

桌面端 `app_setting` 中 `key = 'budget'` 的 JSON 与移动端 `budgetSettings` 结构对齐：

```json
{
  "cycleEnabled": true,
  "startDay": 26,
  "endDay": 25,
  "incomeMode": "current"
}
```

- 桌面端导入移动端：写入 `app_setting`；
- 移动端导入桌面端：读取 `app_setting` 后写回 `BudgetPreferences`；
- 缺失时保留接收端当前配置，不重置为默认值。

### 6.4 工资算税配置

桌面端 `app_setting` 中 `key = 'payroll'` 的 JSON 与移动端 `payrollSettings` 对齐：

```json
{
  "salaryTaxMonthMode": "current"
}
```

移动端从桌面 `.db` 恢复时会读取该配置并写回 `PayrollPreferences`；移动端 JSON 备份也会携带 `payrollSettings`。缺失时保留移动端当前配置。

## 7. 设备字段与隐私

快照当前写入两个独立字段：

```swift
device: UIDevice.current.name
hardware: {
    identifier: uname().machine   // 例：iPhone17,1
    name: 内置映射表              // 例：iPhone 16 Pro
}
```

说明：

- `device` 是用户可见的设备名。模拟器上通常显示 `iPhone 18 Pro`；真机在 iOS 16+ 无 user-assigned-device-name 权限时通常返回 `iPhone`/`iPad`，也可能返回用户自定义名称。
- `hardware.identifier` 是**精确硬件标识**，如 `iPhone17,1`。这是本次新增的主动型号字段。
- `hardware.name` 是 App 内置映射得到的人类可读型号名；未收录的新机型回退为 identifier，模拟器回退为 `iOS Simulator`。
- 不包含 UDID、序列号、IMEI、广告标识或任何账号信息。
- `hardware` 为可选字段：旧快照没有该字段时仍可正常恢复；新客户端恢复旧快照时也不会失败。
- 该字段会随 JSON 一起写入用户选择的文件夹；如果文件夹是 iCloud Drive，Apple 会按用户 Apple ID 同步该文件。

如果后续需要减少设备可识别性，可以把 `DeviceHardware.current` 置为 `nil`，或只保留 `identifier` 不写 `name`；协议保持向后兼容。

## 8. 读取与校验

- `backupInfo(for:)` 只读取 JSON 顶层数组长度生成预览计数，不会反序列化全部业务对象。
- 正式恢复使用 `JSONDecoder` 解码 `Payload`，缺少必填字段会失败。
- `budgetSettings` 是可选字段，用于兼容旧快照。
- `payrollSettings` 是可选字段，旧快照缺失时按 nil 处理。
- `hardware` 是可选字段，旧快照缺失时按 nil 处理。
- `sceneProfiles`、`sceneSamples` 是可选字段，旧快照缺失时按 nil 处理。
- 未知字段会被 `Codable` 忽略；新增可选字段不会破坏旧客户端。
- 当前没有显式 schema 版本、签名、校验和或加密。

## 9. 恢复安全边界

- 恢复前 UI 会提示覆盖本机全部数据，并建议先手动备份。
- 当前 `restore` 实现本身不会自动生成“恢复前快照”；协议使用者应先调用一次 `writeBackup` 再恢复。
- iOS JSON 恢复不覆盖银行目录，本机银行目录保留。
- 桌面 `.db` 恢复会先删除本机银行目录，再按 `deposit_bank` 和存款引用重建。
- 同步文件夹通过 security-scoped bookmark 访问；权限失效时返回 `folderAccessDenied`。

## 10. 安全与隐私注意

- 快照是明文 JSON，包含账单、备注、工资、个税、存款、预算以及硬件型号标识等敏感数据。
- `record-pending-bills.json`、`record-merchant-categories.json`、`record-scene-profiles.json`、`record-scene-profile-samples.json`、`record-scene-records.json` 也是明文文件，可能包含商户、金额、日期、分类映射、OCR 样本和识别记录，需按同等敏感级别保护。
- 场景识别记录的媒体文件（图片/录屏）只在本机，不进入同步文件夹；记录元数据会同步。
- 安全性依赖用户选择的存储位置和系统文件保护；App 不做额外加密。
- 不要把快照发送到未授权的第三方服务。
- 若后续需要跨账号/跨组织同步，应增加加密、签名、版本和冲突解决机制，而不是直接复用当前“整库覆盖”语义。

## 11. 待确认账单同步文件

### 11.1 文件

- 云端文件名：`record-pending-bills.json`
- 本地文件名：`pending-bills.json`（Application Support）
- 类型：固定名字同步文件
- 不参与 `record-backup-*` 的版本列表、裁剪和整库恢复
- 不保存原始录屏、图片或视频

> 当前新导入流程主要写入场景识别记录；本文件用于兼容旧版待确认数据和仍在使用 pending 流程的版本。新流程不再新增 pending 条目；如果已选同步目录且远端文件不存在，前台同步可能生成一份空文件。

### 11.2 JSON 结构

```json
{
  "version": 1,
  "items": [
    {
      "id": "UUID",
      "date": "2026-11-30T14:51:00Z",
      "amount": 69.0,
      "typeRaw": "expense",
      "category": "交通",
      "subCategory": "打车",
      "remark": "滴滴出行",
      "createdAt": "2026-11-30T14:52:00Z",
      "updatedAt": "2026-11-30T14:52:00Z"
    }
  ],
  "tombstones": [
    {
      "id": "UUID",
      "deletedAt": "2026-11-30T15:00:00Z"
    }
  ]
}
```

| 字段 | 类型 | 说明 |
|---|---|---|
| `version` | int | 当前为 `1` |
| `items[].id` | UUID | 本地唯一标识 |
| `items[].date` | ISO8601 | 账单时间 |
| `items[].amount` | double | 正数金额 |
| `items[].typeRaw` | string | `expense` / `income` |
| `items[].category` | string | 一级分类 |
| `items[].subCategory` | string | 子分类 |
| `items[].remark` | string | 商户或备注 |
| `items[].createdAt` | ISO8601 | 创建时间 |
| `items[].updatedAt` | ISO8601 | 最后修改时间 |
| `tombstones[].id` | UUID | 已删除记录 |
| `tombstones[].deletedAt` | ISO8601 | 删除时间 |

### 11.3 同步与冲突

- 启动、回到前台、从相册导入、修改或删除待确认账单时同步。
- 本地和远端按 `id` 合并，保留 `updatedAt` 更新的版本。
- `tombstones` 按 `id` 合并，保留更晚的 `deletedAt`；只保留最近 90 天。
- 如果记录 `updatedAt <= deletedAt`，视为已删除。
- pending 文件合并按指纹去重：`分钟时间 | 金额（两位小数） | typeRaw | 归一化 remark`；分类/子分类不参与该文件指纹。同一指纹保留 `updatedAt` 更新的记录。
- 排序：按账单日期倒序。
- 当前没有独立加密、签名或校验和。

### 11.4 与正式账单的关系

> 以下是旧版 pending 流程的兼容说明；当前主流程使用场景识别记录（见第 13 节和第 14.2 节），pending 文件主要为旧数据保留。

- 待确认账单不会自动进入正式账单；只有点击「确认添加」才写入 SwiftData。
- 确认后会从待确认文件移除并写入 tombstone。
- 点击「确认添加」写正式账单前，按 `分钟 + typeRaw + 金额 + 分类 + 子分类 + 归一化备注` 与已有账单去重；如果旧账单只有日期（`00:00:00`）或待确认账单只有日期，则回退到「自然日 + typeRaw + 金额 + 分类 + 子分类 + 归一化备注」匹配，避免旧数据因缺少具体时间被重复导入。
- 删除单条、清空全部、过滤与正式账单重复的记录，都会写 tombstone。
- 在悬浮窗口修改后点击取消，会先批量写回待确认文件，再关闭窗口。
- 版本快照恢复不会覆盖待确认文件。

## 12. 自动学习商户分类映射

### 12.1 文件

- 云端文件名：`record-merchant-categories.json`
- 本地文件名：`merchant-categories.json`（Application Support）
- 类型：固定名字同步文件
- 不参与版本快照恢复

### 12.2 JSON 结构

```json
{
  "version": 1,
  "rules": [
    {
      "merchantKey": "中国电信",
      "category": "居家",
      "subCategory": "话费",
      "hits": 3,
      "updatedAt": "2026-12-01T10:00:00Z"
    }
  ]
}
```

| 字段 | 类型 | 说明 |
|---|---|---|
| `version` | int | 当前为 `1` |
| `merchantKey` | string | 归一化后的商户 key |
| `category` | string | 学习到的一级分类 |
| `subCategory` | string | 学习到的子分类 |
| `hits` | int | 学习命中次数 |
| `updatedAt` | ISO8601 | 最后学习时间 |

### 12.3 学习规则

- 历史版本在待确认页修改分类时立即学习；当前新场景详情页暂未调用新的学习写入，但已有规则仍会被读取和应用。
- 商户 key 的归一化：去空白、标点、符号，只保留字母/数字/汉字，再转小写。
- 忽略空 key、长度小于 2 的 key，以及「其他」「打开」「关闭」。
- 首次学习创建规则；再次学习增加 `hits` 并更新 `updatedAt`。
- 同一商户多个分类时，以最后修改时间为准；`updatedAt` 相同则 `hits` 大者优先。
- 学习映射在本地和云端立即写入；App 启动/回前台时再做一次远端合并。
- 当前没有删除映射的 UI；删除文件或手动编辑文件可清理规则。

### 12.4 应用顺序

新识别账单的最终分类顺序：

1. OCR + 本地关键词规则；
2. AI 服务校正（若启用）；
3. 已有学习映射覆盖；
4. 进入记录详情页，用户仍可手动修改。

因此，用户手动学习过的商户分类优先于 AI 和内置关键词规则。

### 12.5 与版本快照的关系

- 学习映射不写入 `record-backup-*`。
- 恢复版本快照不会清空或覆盖学习映射。
- 换设备时，只要选择同一个同步文件夹，映射文件会独立同步。

## 13. 场景策略与样本同步文件

### 13.1 用户场景策略

- 云端文件名：`record-scene-profiles.json`
- 本地文件名：`scene-profiles.json`（Application Support）
- 类型：固定名字同步文件
- 不参与 `record-backup-*` 的版本列表、裁剪和整库恢复

结构：

```json
{
  "version": 1,
  "profiles": [
    {
      "id": "UUID",
      "name": "微信支付",
      "keywords": ["微信支付", "支付成功"],
      "excludeKeywords": [],
      "dateDirection": "nearest",
      "merchantDirection": "nearest",
      "maxDistance": 0.18,
      "ignoreWords": [],
      "ignoreRegex": [],
      "isEnabled": true,
      "source": null,
      "version": 1,
      "createdAt": "2026-12-03T08:00:00Z",
      "updatedAt": "2026-12-03T08:00:00Z"
    }
  ],
  "tombstones": [
    {
      "id": "UUID",
      "deletedAt": "2026-12-03T09:00:00Z"
    }
  ]
}
```

- 只同步用户自建策略：`source != "remote"`；公共远端策略从远端拉取，不写入该文件。
- 写入时机：新增、编辑、删除、替换用户策略时立即写本地文件和同步文件。
- 读取时机：App 冷启动、回到前台时调用 `SceneProfileStore.syncWithCloud()`。
- 合并规则：按 `id` 保留 `updatedAt` 更新的版本；tombstone 保留更晚的删除时间，只保留最近 90 天。
- 全量快照的 `sceneProfiles` 也只包含用户自建策略；恢复快照会覆盖用户策略，但保留本机已有的公共远端策略。

### 13.2 场景识别样本

- 云端文件名：`record-scene-profile-samples.json`
- 本地文件名：`scene-profile-samples.json`（Application Support）
- 类型：固定名字同步文件
- 不参与 `record-backup-*` 的版本列表、裁剪和整库恢复

结构：

```json
{
  "PROFILE_UUID": {
    "lines": [
      {
        "text": "支付成功",
        "midY": 120.5,
        "minX": 20.0,
        "maxX": 300.0
      }
    ],
    "fallbackDate": "2026-12-03T08:00:00Z",
    "updatedAt": "2026-12-03T08:00:00Z"
  }
}
```

- 写入时机：保存或删除样本时立即写本地文件和同步文件。
- 读取时机：App 冷启动、回到前台时调用 `SceneProfileSampleStore.syncWithCloud()`。
- 合并规则：按 profile key 合并，同一 key 保留 `updatedAt` 更新的样本。
- 全量快照的 `sceneSamples` 也包含该 map；恢复快照会覆盖本机样本。

### 13.3 场景识别记录元数据

- 云端文件名：`record-scene-records.json`
- 本地文件名：`scene-recognition-records.json`（Application Support）
- 类型：固定名字同步文件
- 只同步记录元数据，不同步 `scene-recognition-media/` 下的图片/录屏
- 不参与 `record-backup-*` 的版本列表、裁剪和整库恢复

结构：

```json
{
  "version": 1,
  "records": [
    {
      "id": "UUID",
      "createdAt": "2026-12-03T08:00:00Z",
      "source": "shortcut",
      "mediaKind": "image",
      "mediaFilename": "LOCAL_ONLY.jpg",
      "bills": [],
      "ignored": [],
      "lineTexts": [],
      "processedAt": null,
      "updatedAt": "2026-12-03T08:00:00Z"
    }
  ],
  "tombstones": [
    {
      "id": "UUID",
      "deletedAt": "2026-12-03T09:00:00Z"
    }
  ],
  "processed": [
    {
      "id": "UUID",
      "processedAt": "2026-12-03T09:00:00Z"
    }
  ]
}
```

- 写入时机：新建、更新、标记已处理、删除记录时立即写本地文件和同步文件。
- 云端只写 `processedAt == nil` 的记录；已处理记录仍保留本机，但不进入同步文件。
- `processed` 只同步“已处理”标记，不携带已处理记录的账单、OCR 或媒体。
- 读取时机：App 冷启动、回到前台时调用 `SceneRecognitionRecordStore.syncWithCloud()`；没有文件监听。
- 媒体文件不跨端：其他设备能看到记录和账单，但预览/图片/录屏显示为空；这是当前协议边界。
- 全量快照不包含识别记录和媒体。

#### 13.3.1 跨端合并规则

- **新增**：按记录 `id` 取并集；远端存在的记录会插入本机列表。
- **修改**：同一条记录按 `updatedAt` 做整条记录覆盖，不做字段级合并；旧记录没有 `updatedAt` 时使用 `processedAt`，再回退到 `createdAt`。
- **同时间冲突**：`updatedAt` 相同时本机版本优先，远端版本被忽略。
- **删除**：删除写 tombstone；记录同步时间晚于 `deletedAt` 时记录保留，否则删除生效。
- **删除后修改**：如果修改时间晚于删除时间，记录会重新出现。
- **已处理状态**：本机已处理记录不写入云端记录数组；云端只保留 `processed` 标记，其他设备收到后删除自己的未处理副本。
- **已处理优先级**：本地已处理记录不会被远端未处理记录覆盖；远端已处理标记会清理本地未处理副本。
- **tombstone 生命周期**：只保留最近 90 天；超过 90 天可能被旧设备重新带回。
- **本地容量**：只淘汰已处理记录；本机未处理记录不会被 `trim()` 自动删除。已处理记录超过 10 条时，淘汰最旧已处理记录并写 tombstone。
- **媒体去重边界**：云端按记录 `id` 合并，不按 `mediaHash` 跨端去重；两台设备各自导入同一图片/录屏时，可能保留两条不同 ID 的记录。
- **并发写入风险**：本地修改会先写同步文件；如果两端在未读取远端变更前先后写云，仍存在后写覆盖前写的风险，当前没有文件监听或条目级冲突日志。

### 13.4 不进入云端的本地数据

以下数据当前不走同步文件夹，也不进入全量快照：

- 已处理识别记录本身及其媒体文件 `scene-recognition-media/`（图片/录屏）；云端只保留 `processed` 标记。
- 主 SwiftData 数据库本身；只有生成全量快照时才进入云端。
- AI 服务配置：Endpoint、Model 在 UserDefaults，API Key 在 Keychain。
- 外观、同步文件夹书签、自动备份开关、悬浮按钮位置等本地偏好。
- 系统银行预设；全量快照只包含手动银行。
- 公共远端场景策略；从远端拉取，不上传。
- 桌面版 `.db`：iOS 只读取/恢复，不生成。

## 14. 使用方式与功能说明

### 14.1 首次配置

1. 打开「设置 → 数据 → iCloud 同步」。
2. 选择一个文件夹；建议使用 iCloud Drive 中的固定目录。
3. 可选开启自动备份；自动备份回前台检查，间隔大于 5 分钟才写入。
4. 无需登录业务账号，App 不建立 HTTP/WebSocket 同步连接。

### 14.2 导入与识别

1. 主账单右上角「识图导入」、快捷指令或设置入口进入导入。
2. 当前使用系统 PhotosPicker 单选账单照片或录屏。
3. 识别完成后写入场景识别记录，并在主界面提示有新的待处理记录。
4. 从待处理入口直接打开记录详情，核对并确认后才写入正式账单。
5. 旧版待确认账单仍通过 `record-pending-bills.json` 兼容同步。

### 14.3 商户分类学习

1. 学习规则保存在本机 `merchant-categories.json`，并同步为 `record-merchant-categories.json`。
2. 当前版本保留读取/合并/应用逻辑；新的场景详情页暂未调用新的学习写入。
3. 历史规则仍会在识别时应用，且不反推已有正式账单。

### 14.4 版本备份与恢复

1. 「iCloud 同步」中手动备份，或开启自动备份。
2. 版本文件为 `record-backup-yyyyMMdd-HHmmss-<deviceID>.json`，只保留最近 5 份。
3. 版本快照可合并或整库覆盖。合并使用 v2 字段级三方合并；覆盖恢复会替换账单、分类、自定义银行、存款、工资、年终奖、预算和设置。
4. 待确认账单、分类映射、场景策略、场景样本和识别记录元数据是独立同步文件，不在版本快照内，也不会被版本恢复覆盖；识别媒体仅在本机。
5. 恢复前 App 建议先手动备份；恢复本身不会自动生成恢复前快照。

### 14.5 多端与隐私

- 只有同步文件夹位于 iCloud Drive 且登录同一 Apple ID 时，才会由系统跨设备同步。
- 桌面端读取 `.record-state-*` 作为 v2 合并源，并扫描 `record-backup-*` 版本快照；固定名字同步文件按各自规则镜像或读取，不进入 v2 主数据。
- 待确认账单、分类映射、场景策略、场景样本、识别记录和版本快照都是明文 JSON。
- AI 服务的 Endpoint、Model 和 API Key 不进入同步目录；API Key 仅保存在本机 Keychain。
- 未处理识别记录元数据会上传；已处理记录本身和原始录屏/截图媒体文件不上传。

## 15. 代码位置

- 快照写入/读取/恢复：`Record-iOS/Features/Settings/SyncFolderService.swift`
- 移动端目录扫描（含 `记账清单/`、`Record备份-*`）：`SyncFolderService.loadBackups`
- 设备硬件标识采集：`Record-iOS/Features/Settings/SyncFolderService.swift` 中的 `DeviceHardware`
- 预算配置模型：`Record-iOS/Models/BudgetPreferences.swift`
- 工资算税配置：`Record-iOS/Models/PayrollPreferences.swift`
- 工资/年终奖算税：`Record-iOS/Models/PayrollTax.swift`
- v2 合并与冲突解析：`Record-iOS/Features/Settings/SyncV2Merge.swift`
- v2 冲突选择 UI：`Record-iOS/Features/Settings/SyncConflictView.swift`
- 自动合并协调：`Record-iOS/Features/Settings/AutoSyncCoordinator.swift`
- 稳定 ID/迁移/墓碑：`Record-iOS/Models/StableUUID.swift`、`SyncIdentityMigrator.swift`、`SyncTombstoneStore.swift`
- 平台枚举：`Record-iOS/Models/SyncPlatform.swift`
- 版本列表/对比 UI：`Record-iOS/Features/Settings/SettingsView.swift`
- 桌面 `.db` 导入：`Record-iOS/Features/Settings/DesktopSnapshot.swift`
- 自动备份触发：`Record-iOS/ContentView.swift`；同步前备份：`SyncFolderService.backupBeforeSync` / `AutoSyncCoordinator`
- 待确认账单同步/合并：`Record-iOS/Features/Pending/PendingBillStore.swift`
- 待确认账单模型：`Record-iOS/Features/Pending/PendingBill.swift`
- 商户分类学习/合并：`Record-iOS/Features/Pending/CategoryLearningStore.swift`
- 场景策略同步/合并：`Record-iOS/Features/Pending/SceneRecognitionModels.swift`
- 场景样本同步/合并：`Record-iOS/Features/Pending/SceneProfileSampleStore.swift`
- 场景识别记录同步/本地媒体：`Record-iOS/Features/Pending/SceneRecognitionRecordStore.swift`
- AI 分类与内容校正：`Record-iOS/Features/Pending/AIClassificationService.swift`

## 16. v2.1 可合并同步协议（已实现）

> 当前 iOS 端已实现 v2 合并、冲突选择、固定状态文件、自动合并和平台标记；桌面端 v2.9 已写入同一套 `schemaVersion: 2` 交换格式。
> v1 恢复仍会整库覆盖，不能保留本机新增/删除/修改；需要合并时使用 v2 快照。

### 16.1 目标

解决两端各自新增、删除、修改后，B 同步 A 时不必抛弃本机数据。

核心原则：

- 默认「合并」，保留「覆盖本机」作为单独的高风险操作。
- 所有可同步实体使用稳定 `syncID`。
- 删除使用墓碑，不做物理消失。
- 同一记录两端都改时做字段级合并；只有真正冲突才弹窗。
- 墓碑保留 5 年。
- 旧 v1 快照通过首次启动迁移兼容，但 v1 无法做字段级合并。

### 16.2 稳定身份与元数据

所有同步实体增加：

| 字段 | 类型 | 说明 |
|---|---|---|
| `syncID` | UUID | 跨设备稳定 ID，不使用本地 SwiftData ID |
| `updatedAt` | Date | 最后修改时间 |
| `deletedAt` | Date? | 删除墓碑；正常状态为 nil |
| `originPlatform` | string? | 来源平台：`ios` / `desktop`，用于合并时展示来源 |

覆盖实体：

- 账单 `RecordItem`
- 分类、子分类 `CategoryItem`
- 自定义银行 `Bank`
- 存款 `DepositRecord`
- 工资 `SalaryRecord`
- 年终奖 `AnnualBonus`
- 预算 `BudgetItem`

分类和银行使用 `syncID` 做合并身份；当前账单分类、子分类、存款银行仍以名称存储，名称关联的 ID 化是后续目标。

### 16.3 v2 快照结构

当前 v2 快照使用与 v1 相同的顶层字段，并增加 `schemaVersion`、`deviceID`、`platform`、`tombstones`，实体增加 `syncID`、`updatedAt`、`deletedAt`、`originPlatform`：

```json
{
  "schemaVersion": 2,
  "deviceID": "UUID",
  "platform": "ios",
  "createdAt": "2026-12-03T12:00:00Z",
  "device": "iPhone",
  "hardware": {
    "identifier": "iPhone17,1",
    "name": "iPhone 16 Pro"
  },
  "records": [
    {
      "syncID": "UUID",
      "updatedAt": "2026-12-03T08:00:00Z",
      "deletedAt": null,
      "originPlatform": "ios",
      "date": "2026-12-03T08:00:00Z",
      "amount": 30.0,
      "typeRaw": "expense",
      "category": "餐饮",
      "subCategory": "三餐",
      "remark": "午餐",
      "countInBudget": true
    }
  ],
  "categories": [],
  "customBanks": [],
  "deposits": [],
  "salaries": [],
  "bonuses": [],
  "budgets": [],
  "budgetSettings": {},
  "payrollSettings": {},
  "tombstones": [
    {
      "type": "record",
      "syncID": "UUID",
      "deletedAt": "2026-12-03T09:00:00Z"
    }
  ]
}
```

文件名：
- `.record-state-<deviceID>.json`：每台设备的隐藏固定状态文件，随备份覆盖更新，自动合并优先读取。
- `record-backup-yyyyMMdd-HHmmss-<deviceID>.json`：版本快照，保留最近 5 份，可合并或覆盖恢复。

### 16.4 三方合并

每台设备按远端 `deviceID` 保存上次成功合并后的 Base 状态，避免多个 peer 互相覆盖。B 同步 A 时使用：

- Base：B 上次与 A 同步后的远端状态
- Local：B 当前状态
- Remote：A 的设备状态

按 `syncID` 对齐后：

#### 新增
- A 有、B 没有：加入 B。
- B 有、A 没有：保留 B。
- 两端都新增：ID 不同，默认保留两条；可按内容指纹提示重复，但不自动合并。

#### 修改
逐字段比较 Base / Local / Remote：

- 只有一边改：采用改动值。
- 两边改了不同字段：自动合并。
- 两边改了同一字段且值不同：进入冲突列表。
- 两边改成相同值：直接通过。

#### 删除
- 一边删除、另一边未改：删除。
- 两端都删除：保留墓碑。
- 一边删除、另一边修改：冲突弹窗，选择「保留删除」或「恢复并保留修改」。
- 远端实体数组里 `deletedAt` 非空的项不参与新增/更新，删除只按 `tombstones` 处理，避免删除项被重新插入。
- 选择「恢复并保留修改」后，Base 中的删除墓碑会抑制同一远端的重复删除冲突；只有 Base 没有对应墓碑时才会再次提示。
- 墓碑保留 5 年后清理；接受极旧设备可能复活数据的边界。

#### 无 Base 的记录
首次迁移、首次同步或远端独立生成的记录没有 Base。若 ID 相同但字段不同，按冲突处理，避免静默覆盖。

### 16.5 字段级冲突

冲突项包含实体、字段、本机值、对方值以及双方平台：

```json
{
  "entityType": "record",
  "syncID": "UUID",
  "field": "remark",
  "local": "和同事午餐",
  "remote": "客户午餐",
  "localPlatform": "ios",
  "remotePlatform": "desktop"
}
```

UI 按字段展示本机/对方值及 `iOS`/`Mac` 来源，支持：

- 使用本机
- 使用对方
- 逐项选择
- 对删除/修改冲突选择保留本机或删除

当前实现采用 snapshot plan：合并先在一个独立的内存 ModelContext 中跑完，得到最终 snapshot、墓碑、预算/工资设置和冲突列表；主数据、Base、墓碑文件在确认前都不改。用户确认后一次性把 snapshot 应用到主 context，再应用冲突选择和 Base；取消只丢弃 plan，不需要 rollback 主数据。墓碑和预算/工资设置同样只在确认后落盘。

### 16.6 分类与银行

- 分类、银行、存款使用 `syncID` 作为合并身份；当前账单仍保存分类名称，分类改名时合并逻辑会联动更新账单引用。
- 默认分类和旧导入使用内容确定性 ID，两台设备对同一批数据得到相同 ID。
- 重命名/排序不改变 `syncID`；分类改名会同步账单分类/子分类、子分类父名和预算名称。
- 账单、银行、存款、工资、年终奖、预算删除写墓碑；分类当前 UI 走归档、不主动产生分类墓碑，但会应用和转发远端分类墓碑。

### 16.7 旧数据与旧快照迁移

#### 本机数据迁移
首次启动执行 `MigrationV2`：

1. 给所有实体生成 `syncID`。
2. 建立分类/银行名称到 ID 的映射，回填账单和存款引用。
3. 补 `updatedAt` / `deletedAt`。
4. 生成第一份 v2 Base。
5. 写入迁移版本标记，保证幂等。
6. 迁移前保留一份 v1 快照，失败可回滚。

#### v1 快照
v1 快照没有 `syncID`，无法做字段级合并：

- 新 App 可以读取 v1，但导入时按内容生成新 ID。
- 提示「旧备份只能作为新记录合并，可能产生重复」。
- 不承诺 v1 与本地数据做精确合并。
- 旧 App 不读取 v2；v2 文件用新前缀隔离。

### 16.8 文件布局与同步流程

每台设备写自己的状态文件：

```text
.record-state-<deviceID>.json
record-backup-yyyyMMdd-HHmmss-<deviceID>.json
```

B 同步 A：

0. 同步开始前先写一份本机备份和固定状态文件；备份失败则中止本次同步。
1. 取修改时间最新的一个其他设备 `.record-state-*` 状态文件自动合并；有冲突时暂停，下次继续。
2. 读取 B 的 Local、A 的 Remote，以及按 A 的 `deviceID` 保存的 Base。
3. 在独立内存 context 中执行三方合并，生成 snapshot plan；主数据、Base、墓碑和设置不落盘。
4. 无冲突直接用 plan 应用到主 context 并更新 Base。
5. 有冲突展示逐字段选择弹窗；确认后应用 plan、写 Base，取消只丢弃 plan。
6. 合并后更新 B 本地数据；后续备份写 B 自己的状态文件，不覆盖 A 的文件。

版本快照 `record-backup-*` 与状态文件使用同一 v2 数据格式；版本快照可手动选择合并或覆盖恢复。

### 16.9 设置类数据

预算设置、工资算税设置是单例对象，使用字段级 Base/Local/Remote 合并：

- 两边改不同字段自动合并。
- 同一字段冲突进入同一冲突页，支持逐字段选择本机/对方。
- 未设置过的字段使用默认值。
- 不把 API Key、AI Provider 密钥写入快照。

### 16.10 实施阶段

1. 数据模型增加 `syncID`、`updatedAt`、`deletedAt`、`originPlatform`，完成本地迁移。
2. v2 DTO、墓碑、按远端设备隔离的 Base 存储。
3. 账单、分类、银行、存款、工资、年终奖、预算字段级合并。
4. 冲突选择、同步摘要、「合并/覆盖」入口。
5. 每设备状态文件、自动合并、5 年墓碑清理。
6. v1 快照导入兼容。
7. 桌面端写入 v2、平台标记，并按最新一个 peer 自动合并。

### 16.11 验收场景

- A 新增、B 新增：合并后两条都在。
- A 删除、B 未改：删除。
- A 删除、B 修改：弹删除/保留冲突。
- A 改字段 1、B 改字段 2：自动合并。
- A/B 改同一字段：弹字段级冲突。
- 两端都删除：墓碑一致。
- 分类改名、银行改名：账单关联不丢。
- 旧 v1 快照导入：不崩溃，提示重复风险。
- 5 年墓碑清理：旧墓碑不无限增长。
- 两端并发写：不因单一整库文件互相覆盖。

### 16.12 当前实现进度（2026-12-04）

已实现：

- 七类同步实体增加可选 `syncID` / `updatedAt` / `deletedAt` 字段；现有数据首次启动生成稳定 ID。
- 旧数据迁移使用内容确定性 UUID，两台设备从同一份旧数据迁移时得到相同 ID，避免首轮同步重复。
- 新快照写入 `schemaVersion: 2`、`deviceID`、`platform`、实体 `syncID`、`originPlatform` 和 `tombstones`；旧 v1 快照仍可覆盖恢复。
- 同步列表显示来源平台；冲突弹窗显示本机/对方平台，实体创建时记录 `originPlatform`，后续编辑不会改变来源。
- 每次备份同时写隐藏的 `.record-state-<deviceID>.json` 固定状态文件（每设备覆盖为最新一份），版本快照仍保留最近 5 份。
- 设置页可开启“自动合并”：App 回到前台后只比较最新一个其他设备状态文件并合并；有冲突时弹出逐字段选择。
- Base 按远端 `deviceID` 分开保存，避免在多台设备之间来回同步时互相覆盖 Base。
- 新增 v2 合并服务：账单、分类、银行、存款、工资、年终奖、预算按字段三方合并；首次无 Base 时冲突保留本机值。
- 账单新增、修改、删除和删除墓碑；远端墓碑可删除本机记录，本机修改较新时保留并报告冲突。
- 银行/存款/薪酬/年终奖/预算删除也会写墓碑；本地更新较新而远端已删除时进入删除冲突，由用户选择保留本机或删除。
- 同步界面对 v2 快照显示「合并」，保留「恢复到本机」覆盖入口，并显示变更摘要和冲突数量。
- 自动合并与桌面端均按最新一个 peer 检查。
- 手动合并和自动合并开始前都会自动写一份本机备份；自动合并每个同步周期只备份一次，备份失败会中止同步。
- 账单、分类、银行、存款、工资、年终奖、预算冲突均进入选择弹窗；删除与修改冲突可选择保留本机或删除。
- 分类改名会联动更新账单引用、子分类父名和预算名称。
- 合并 Base 保存为本次远端快照；有冲突时确认后才写 Base，取消不改变 Base。
- 合并通过独立 snapshot plan 计算，确认前不改主数据、墓碑、预算/工资设置；取消只丢弃 plan。
- 预算/工资设置也接入冲突页，支持逐字段选择。
- 冲突保留本机后，重复同步同一远端不会把本机值回滚。
- 覆盖恢复/清空数据会清理 Base 与本地墓碑。

已知限制：

- 分类墓碑策略：当前 UI 使用归档，不主动生成分类墓碑；远端分类墓碑会应用并转发。
- 覆盖恢复（v1/.db）仍不会自动生成恢复前快照，恢复前 UI 仅提示手动备份。
- snapshot plan 在确认后通过完整快照恢复主数据，会重建 SwiftData 对象；大数据量下比增量 diff 更重。
