<div align="center">
  <img src="./docs/images/icon.png" width="96" alt="记账清单">
  <h1>记账清单</h1>
  <p>把日常收支、预算、工资与存款，整理成一份清晰的本地账本。</p>
  <p><code>iOS 18+</code> · SwiftUI · SwiftData · Swift Charts</p>
</div>

**记账清单 iOS** 是把「记账清单」桌面版重构为 iPhone 原生应用的本地优先版本：账单、预算、工资、年终奖、存款和年度分析收进一个 App，数据默认只保存在本机 SwiftData 中；需要跨设备时，可把 JSON 快照写进 iCloud Drive、OneDrive 或任意文件目录，不依赖 CloudKit 付费账号。

## ✨ 它能做什么

- **快速记账**：底部中央「＋」一屏完成类型、金额、分类、日期和备注；支出与收入用不同颜色区分，记完回到原列表。
- **按天回看**：月度汇总固定在顶部，账单按日期分组；月份选择覆盖所有有记录的月份，不再限制最近 30 个月，支持关键词搜索和组合筛选。
- **分析概览**：默认「全部时间」，也可切到任意单月；月份、年度和工资年份统一用底部滚轮选择；环形图展示分类占比，分类明细继续下钻到子分类和单笔账单。
- **年度分析**：结余、近五年收支、支出月历、分类汇总；点击近五年柱状图中的年份只切换该年高亮及下方月历/分类汇总，不改变五年范围；只有右上角年份滚轮切换时才以所选年份为基准重排近五年。时间线串起全年关键事件。
- **资产中心**：预算、工资、存款三段切换，默认进入预算；预算进度、超支、工资个税和存款利息集中展示。
- **工资与个税**：累计预扣预缴税率表、五险一金扣除、本月/上月算税归属和年终奖单独计税；输入期间不实时重算，收起键盘或点完成后更新；工资页默认当前年份，并可用「计入 / 不计入」控制是否进入账单月收入与分析。
- **历史税额校准**：App 启动、切换算税月份、保存或删除工资时，检测历史税额差异并弹窗询问「重算 / 保留历史数据」；手动税额在日期和金额输入未变时保留。
- **银行与存款**：内置银行目录使用真实 Logo；存款自动计算利息与到期时间，支持排序、更新和删除。
- **搜索历史**：搜索页记录最近 10 条关键词，点历史直接重搜；记录只保存在本机。
- **本地优先同步**：v2 JSON 快照按稳定 ID 合并，默认合并不再整库覆盖；支持自动备份、自动合并和冲突字段逐项选择，也支持恢复桌面版 `.db` 快照。
- **Excel 全量互通**：导出 8 个工作表；导入前预览各表条数，再选择合并导入或清空 Excel 中存在的表后覆盖导入。
- **照片/录屏账单识别**：通过快捷指令或主账单入口把账单图片/录屏交给 App；识别结果先进入「待确认账单」，可修改时间、金额、分类和备注，确认后才写入正式账单。
- **待确认与识别来源**：多个图片/录屏结果可先在「选择识别来源」中选一份核对；确认入账时按「分钟 + 金额 + 分类 + 备注」精确去重，历史日期记录按自然日兜底。
- **场景识别与 AI**：设置中提供「导入和识别结果」和「AI 账单分类」；点开识别记录进入「识别详情」，可查看原图/录屏、用一句话让 AI 校正、逐笔核对并保存；AI 为可选能力，API Key 只存本机 Keychain，默认关闭。
- **App Icon**：使用 01A「账页紫光 · 金币印章」，源文件在 `prototype/icons/01-ledger-glow.svg`。

## 📸 功能展示

### 账单 · 一屏回看

<img src="./docs/images/guide-ledger.png" width="860" alt="账单、月份选择与组合筛选">

月度汇总、按天分组、月份选择、搜索与组合筛选都在一个页面完成；顶部固定本月支出、收入和结余；有识别结果时右侧出现「待确认」悬浮入口。

### 记一笔 · 一屏完成

<img src="./docs/images/guide-editor.png" width="860" alt="记一笔、选择分类与账单详情">

类型、金额、分类、日期和备注一次填完；分类与子分类都有对应图标，保存后回到原列表。

### 待确认 · 识别后先核对

<img src="./docs/images/guide-pending.png" width="860" alt="待确认账单与选择识别来源">

图片、录屏和快捷指令识别结果先进入「待确认账单」；可修改时间、金额、分类和备注，确认后才写入正式账单。多个来源时先选择识别来源，避免不同账单混在一起。

### 分析 · 从占比到下钻

<img src="./docs/images/guide-analysis.png" width="860" alt="分析概览与分类下钻">

默认「全部时间」，环形图按支出分类汇总；分类明细展示图标、金额、占比和进度条，点击继续下钻。

### 时间选择 · 滚轮

<img src="./docs/images/guide-wheel.png" width="860" alt="概览月份、年度与工资年份的滚轮选择">

概览的月份、年度的年份和工资页的年份统一改为底部时间滚轮；上滑选择，点「完成」应用，「全部时间 / 全部年份」也保留在滚轮里。

### 年度 · 时间与结构

<img src="./docs/images/guide-yearly.png" width="860" alt="年度分析与时间线">

结余、近五年收支、支出月历和分类汇总集中在年度页；时间线按「最后一笔 / 大额支出 / 最大一笔支出 / 最大一笔收入」串起全年事件。

### 资产 · 预算与工资

<img src="./docs/images/guide-assets.png" width="860" alt="资产预算、工资列表与工资详情">

预算、工资、存款三段切换，默认预算。工资页默认当前年份，并可用「计入 / 不计入」控制是否进入账单月收入与分析；工资详情固定展示算税月份、累计税率、税前和税额，不再提供手动税额切换。

### 存款 · 银行与利息

<img src="./docs/images/guide-deposit.png" width="860" alt="存款列表、新增存款与银行管理">

顶部固定银行数、存款笔数、总金额和总利息；存款利息与到期时间自动计算，银行管理使用真实银行 Logo。

### 设置 · 数据、识别与分类

<img src="./docs/images/guide-settings.png" width="860" alt="设置、自定义分类与数据处理">

设置页集中管理数据处理、iCloud 同步、导入和识别结果、AI 账单分类、外观、自定义分类和反馈入口。

### 识别与 AI · 可选能力

<img src="./docs/images/guide-scene-ai.png" width="860" alt="导入和识别结果、识别详情与 AI 服务">

「导入和识别结果」可回看图片/录屏识别记录、重新解析并同步公共场景策略；点开记录进入「识别详情」，可查看原图/录屏、AI 校正和逐笔核对；「AI 账单分类」支持配置多个 OpenAI 兼容服务，API Key 只保存本机，默认关闭。

### 同步 · 自动合并与冲突选择

<img src="./docs/images/guide-sync.png" width="860" alt="iCloud 同步、版本选择与同步冲突">

选择同步目录与版本；云端快照默认合并到本机，不再整库覆盖。同一字段两端都改时进入「选择合并来源」逐项确认，合并前自动备份本机。

## 🛫 快速开始

### 环境

- macOS + Xcode（iOS 18 SDK 或更高）
- iPhone 模拟器或 iOS 18+ 真机
- 无需 CocoaPods / 第三方运行时依赖

### 运行

```bash
open Record-iOS.xcodeproj
```

选择 `Record-iOS` scheme 和 iPhone 模拟器后运行。

命令行构建：

```bash
xcodebuild \
  -project Record-iOS.xcodeproj \
  -scheme Record-iOS \
  -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  build CODE_SIGNING_ALLOWED=NO
```

### 首次使用

1. 在「账单」页点底部中央「＋」，添加第一笔记账。
2. 在「资产」页维护预算、工资和存款；工资会自动按累计预扣计算个税。
3. 在「设置 → iCloud 同步」选择同步目录，建立第一份 JSON 快照。
4. 在「设置 → 数据处理」导出 Excel 做备份，或导入已有账本。

## ☁️ 数据与同步

### 文件夹 JSON 快照

同步目录默认为 `记账清单/`，移动端会识别：

```text
<用户选择的目录>/记账清单/
├── record-backup-20261126_143000.json
├── .record-state-<deviceID>.json
├── record-pending-bills.json
├── record-merchant-categories.json
├── record-scene-profiles.json
├── record-scene-profile-samples.json
├── record-scene-records.json
├── record_20261126_143000.db
├── latest.json
└── *.categories.json
```

- `record-backup-*.json`：移动端 JSON 版本快照，包含账单、预算、工资、年终奖、存款、分类、手动银行、预算/工资配置、用户场景策略和场景样本。
- `.record-state-<deviceID>.json`：每台设备固定状态文件，隐藏保存在同步目录，随备份覆盖更新，只保留最新一份；不进入版本列表，自动合并使用。
- 账单、工资、年终奖、预算、存款、银行严格以 `syncID` 作为身份；分类仍按「父分类 + 名称」唯一。
- 启动、同步或恢复后检查同内容但不同 `syncID` 的数据组，弹窗支持逐组保留或合并；合并会保留最新整条并给其余记录写墓碑。
- 桌面 `.db` 导入工资时优先沿用 `salary_record.syncUuid`；只有旧库没有该列时才回退到内容派生 ID。新工资记录使用持久 UUID，不因税率修正改变身份。
- 快照包含来源平台信息；同步列表和冲突选择会显示 iOS/Mac 来源。
- `record-pending-bills.json`：待确认账单同步文件，不是版本快照；当前新流程不再新增 pending 条目，仅兼容旧数据，可能为空。
- `record-merchant-categories.json`：商户分类学习规则同步文件，不是版本快照。
- `record-scene-profiles.json`：用户自建场景策略同步文件，不是版本快照；公共远端策略不上传。
- `record-scene-profile-samples.json`：场景识别样本同步文件，不是版本快照。
- `record-scene-records.json`：未处理场景识别记录元数据同步文件，不是版本快照；只同步未处理记录，不传图片/录屏媒体，已处理记录只留本机。
- 固定名字同步文件是“变更即写、冷启动/回前台读取合并”，不是实时文件监听；版本恢复不会覆盖它们。场景识别记录按 `id` 整条 LWW 合并，删除用 tombstone（90 天），本地只留 10 条，超限会同步删除；媒体不传。
- 设置页可开启“自动合并”：回到前台读取其他设备最新状态文件并合并；有冲突会弹出逐字段选择。
- 场景识别媒体 `scene-recognition-media/` 只在本机，不进入同步目录。
- `record_*.db`：桌面版 SQLite 快照，恢复时保留本机内置银行，导入桌面端自定义银行。
- `latest.json`：桌面端版本提示，移动端不读取。
- 不使用 CloudKit / OneDrive SDK；依赖系统文件同步。v2 版本快照支持按稳定 ID 合并，账单按字段三方合并；固定名字同步文件按 `updatedAt` / tombstone 合并，但没有实时文件监听。
- v2 合并前会自动把本机数据写成备份快照；选择旧版 JSON 快照或桌面 `.db` 覆盖恢复前，仍建议先手动备份。

协议细节见 [`docs/mobile-backup-sync-protocol.md`](docs/mobile-backup-sync-protocol.md)；v2 已支持全实体字段级合并、逐字段冲突选择和桌面端快照互操作。数据表结构与单元/UI 测试用例见 [`docs/data-tables-and-tests.html`](docs/data-tables-and-tests.html)。

### Excel 导入导出

- 导出 8 个工作表：账单、预算、工资、年终奖、存款、银行、分类、设置。
- 导出使用系统「保存到文件」，保存成功会提示。
- 导入前预览各表条数，可选择「合并导入」或「覆盖导入」。
- 覆盖只清空 Excel 中存在的表；合并会追加账单、工资、年终奖和存款，可能产生重复记录。
- CSV 仍可用于只导入账单。

### 历史税额校准

- 启动时检测历史工资税额与当前税率表的差异，弹窗询问是否重算。
- 选择「保留历史数据」会记录当前税率表版本，避免每次启动重复提示。
- 选择「重算」只更新税额和税率，不改动基本工资、加班费、奖金和五险一金。

### 照片/录屏账单识别

1. 快捷指令中新建快捷指令，接收分享面板的图片或视频。
2. 添加「导入账单照片或录屏」动作，把输入连接到「账单照片或录屏」参数。
3. 在相册分享图片/录屏时运行该快捷指令，App 会识别账单并保存为场景识别记录。
4. 识别完成后点击「进入 App 查看」，会直接打开对应记录详情；识别结果先进入「待确认账单」，可修改后确认入账。
5. 多个未处理来源会先弹出「选择识别来源」；确认入账时自动跳过与正式账单重复的记录。
6. 动作同时输出 JSON（`count` + `items`），可在快捷指令下一步用「获取字典」解析。

旧版待确认数据仍写入 `pending-bills.json` 并同步为 `record-pending-bills.json`；当前主流程写入场景识别记录，图片/录屏媒体保存在本机，不参与云同步。

### 导入和识别结果 / AI 服务

- 设置 →「导入和识别结果」可查看最近识别记录、选择图片/录屏样本、同步公共场景策略；记录可重新解析，删除记录不影响已确认的正式账单。
- 设置 →「AI 账单分类」支持添加多个 OpenAI 兼容服务并选择当前服务；启用后账单文字、商户和金额会发送到配置的接口做分类校正。
- API Key 仅保存在本机 Keychain，不写入同步快照；AI 默认关闭，关闭时不发起任何请求。
- 商户分类学习规则保存在本机 `merchant-categories.json` 并同步为 `record-merchant-categories.json`；当前新场景详情页暂未写入新的学习规则，历史规则仍会在识别时应用。

## 🗂 数据存储

本机：

```text
Library/Application Support/Record.store
```

- SwiftData 数据库：账单、分类、银行、存款、工资、年终奖、预算。
- 工资算税配置：`UserDefaults` key `record.payroll.preferences.v1`。
- 预算配置：`UserDefaults` key `record.budget.preferences.v1`。
- 搜索历史：`UserDefaults` key `record.search.history.v1`。
- 旧版待确认数据：`Application Support/pending-bills.json`；同步目录同名文件为 `record-pending-bills.json`。
- 商户分类学习映射：`Application Support/merchant-categories.json`；同步目录同名文件为 `record-merchant-categories.json`。
- 用户场景策略：`Application Support/scene-profiles.json`；同步目录同名文件为 `record-scene-profiles.json`。
- 场景识别样本：`Application Support/scene-profile-samples.json`；同步目录同名文件为 `record-scene-profile-samples.json`。
- 场景识别记录：`Application Support/scene-recognition-records.json`；未处理记录同步为 `record-scene-records.json`，已处理记录仅本机。媒体仍只在本机 `scene-recognition-media/`。
- 内置银行：SwiftData `Bank` 表，`isSystem == true`；首次安装/升级时本地补齐，不写入云快照。
- 手动银行：`isSystem == false`，写入 JSON 快照的 `customBanks`。

模拟器数据可在 Xcode 的 Devices and Simulators 中查看容器；真机数据随 App 卸载删除，重要数据请先建立快照或导出 Excel。

## 🧩 项目结构

```text
Record-iOS/
├── Record-iOS/                 # SwiftUI App 源码
│   ├── Features/
│   │   ├── Ledger/             # 账单、详情、记一笔、搜索、筛选
│   │   ├── Analysis/           # 概览、年度、时间线、分类下钻
│   │   ├── Assets/             # 预算、工资、存款、银行管理
│   │   ├── Pending/            # 场景识别、快捷指令、兼容 pending 数据
│   │   └── Settings/           # 同步、Excel 导入导出、桌面快照
│   ├── Models/                 # SwiftData 模型、种子数据、个税计算
│   ├── Design/                 # 主题、通用组件、日期选择、Toast
│   └── Resources/              # 本地化、银行 Logo、分类图标
├── Record-iOS.xcodeproj/
├── prototype/                  # HTML 高保真原型（30 屏）
│   ├── index.html
│   ├── icons.html              # 5 个 App Icon 方向，01A 已应用
│   └── icons/                  # 1024 SVG 图标源文件
├── tools/
│   └── make_guide_images.py    # 从原型截图生成 README 引导图
├── Scripts/
│   └── gen_l10n.py             # Localizable.strings → L10n.swift
├── docs/
│   ├── mobile-backup-sync-protocol.md
│   └── images/                 # README 引导图
└── README.md
```

## 🛠 开发

### 本地化

修改 `Record-iOS/Resources/zh-Hans.lproj/Localizable.strings` 后生成：

```bash
python3 Scripts/gen_l10n.py
```

### 原型

```bash
python3 prototype/build.py
open prototype/index.html
./prototype/capture.sh
```

原型说明见 [`prototype/README.md`](prototype/README.md)；App Icon 方案见 [`prototype/icons.html`](prototype/icons.html)。

### README 引导图

引导图由 `prototype/shots/` 下的原型分组截图裁切、排版生成，输出到 `docs/images/`：

```bash
./prototype/capture.sh
python3 -m pip install pillow
python3 tools/make_guide_images.py
```

修改原型后，先运行 `./prototype/capture.sh`，再重新生成引导图。

### 调试参数

仅在 DEBUG 构建生效：

| 参数 | 作用 |
| --- | --- |
| `-seedDemo` | 写入演示账单、资产、工资数据 |
| `-tab ledger/analysis/assets/settings` | 启动后直达对应 Tab |
| `-yearly` / `-timeline` | 分析页直达年度 / 时间线 |
| `-openSearch` / `-openFilter` | 打开搜索页 / 筛选页 |
| `-search=公司` | 配合 `-openSearch` 预填并搜索 |
| `-openEditor` | 打开新增账单页 |
| `-salary` / `-budget` / `-deposits` | 资产页直达工资 / 预算 / 存款 |
| `-openSalaryEditor` / `-openBonusEditor` | 打开工资 / 年终奖编辑器 |
| `-openDepositEditor` / `-openBanks` | 打开存款编辑器 / 银行管理 |
| `-openSync` / `-openSyncPicker` | 打开同步页 / 版本选择页 |
| `-openData` / `-excelImportPath <path>` / `-excelImportMode merge|replace` | 打开数据处理 / 自动导入 Excel / 跳过预览直接合并或覆盖 |
| `-skipTaxRecalcPrompt` | 调试时跳过历史税额重算弹窗 |

## ❓ 常见问题

**为什么没有 CloudKit 实时同步？**

当前是「文件夹 JSON 快照」方案：用户选择 iCloud Drive / OneDrive / 本地目录，App 负责写入和恢复快照。免费 Apple ID 可用，也不需要 CloudKit 付费账号。

**内置银行会同步到云端吗？**

不会。内置银行只在本机补齐，JSON 快照只携带手动添加的银行；桌面 `.db` 恢复时保留本机内置银行，导入桌面端非内置银行。

**Excel 导入会覆盖现有数据吗？**

导入前会先预览各表条数，再让你选择合并或覆盖。覆盖只清空 Excel 中存在的表；合并会追加账单、工资、年终奖和存款，可能产生重复记录。

**历史工资税额为什么被改过？**

启动、切换算税月份、保存或删除工资时，App 会检测历史税额与当前税率表的差异，并询问是否重算。选择保留会记录当前税率表版本，不会每次启动重复提示。

## ✅ 当前边界

- 不做账户 / 多用户；不引入银行卡账户体系。
- 不做 CloudKit / 实时双向同步；只在用户选择的文件夹写 JSON / `.db` 快照。
- 不做「不计入统计」；所有账单参与收支与结余，保留「计入预算」。
- Excel 覆盖导入只清空文件中存在的表；合并导入可能产生重复账单/工资/奖金/存款。
- 桌面端导入移动端 JSON 时，`customBanks` 字段需要桌面端同步支持；移动端自身已包含手动银行。
