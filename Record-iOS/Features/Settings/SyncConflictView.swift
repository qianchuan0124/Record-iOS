import SwiftUI

struct SyncConflictPromptView: View {
    @Environment(\.dismiss) private var dismiss
    let report: SyncMergeReport
    let onLater: () -> Void
    let onAllRemote: () -> Void
    let onDetails: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Theme.brand)
                    .frame(width: 58, height: 58)
                    .background(Theme.brandSoft, in: Circle())

                Text(L10n.Sync.conflictPromptMessage(report.conflicts.count))
                    .font(AppFont.secondary)
                    .foregroundStyle(Theme.text2)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 10) {
                    Button {
                        onLater()
                        dismiss()
                    } label: {
                        Text(L10n.Sync.conflictLater)
                            .font(AppFont.important)
                            .foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Theme.border, lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)

                    Button {
                        onAllRemote()
                        dismiss()
                    } label: {
                        Text(L10n.Sync.conflictAllRemote)
                            .font(AppFont.important)
                            .foregroundStyle(Theme.brand)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Theme.brandSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Theme.brandBorder, lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)

                    Button {
                        onDetails()
                        dismiss()
                    } label: {
                        Text(L10n.Sync.conflictDetails)
                            .font(AppFont.important)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 22)
            .background(Theme.background)
            .navigationTitle(L10n.Sync.conflictPromptTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Common.close) {
                        onLater()
                        dismiss()
                    }
                }
            }
        }
        .tint(Theme.brand)
        .presentationDetents([.height(350)])
        .presentationBackground(Theme.background)
        .interactiveDismissDisabled()
    }
}

struct SyncConflictView: View {
    @Environment(\.dismiss) private var dismiss
    let report: SyncMergeReport
    let onCancel: () -> Void
    let onApply: ([UUID: Bool]) -> Void
    @State private var choices: [UUID: Bool]

    private struct TypeGroup: Identifiable {
        let id: String
        let title: String
        let entities: [EntityGroup]
    }

    private struct EntityGroup: Identifiable {
        let id: String
        let title: String
        let meta: String
        let items: [SyncConflict]
    }

    init(report: SyncMergeReport, onCancel: @escaping () -> Void = {}, onApply: @escaping ([UUID: Bool]) -> Void) {
        self.report = report
        self.onCancel = onCancel
        self.onApply = onApply
        _choices = State(initialValue: Dictionary(
            uniqueKeysWithValues: report.conflicts.map { ($0.id, false) }
        ))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L10n.Sync.conflictNote)
                        .font(AppFont.small)
                        .foregroundStyle(Theme.text3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 4)

                    HStack(spacing: 8) {
                        Button {
                            setAll(false)
                        } label: {
                            platformChip(L10n.Sync.conflictAllLocal, color: Theme.brand, selected: allLocal)
                        }
                        .buttonStyle(.plain)

                        Button {
                            setAll(true)
                        } label: {
                            platformChip(L10n.Sync.conflictAllRemote, color: Theme.text3, selected: allRemote)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 4)

                    ForEach(orderedGroups) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.title)
                                .font(AppFont.smallMedium)
                                .foregroundStyle(Theme.text3)
                                .padding(.leading, 4)

                            ForEach(group.entities) { entity in
                                entityCard(entity)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.background)
            .navigationTitle(L10n.Sync.conflictTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Common.cancel) {
                        onCancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.Sync.conflictApply) {
                        onApply(choices)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .tint(Theme.brand)
        .interactiveDismissDisabled()
    }

    private var orderedGroups: [TypeGroup] {
        let order = ["record", "category", "bank", "deposit", "salary", "bonus", "budget", "budgetSettings", "payrollSettings"]
        let grouped = Dictionary(grouping: report.conflicts) { conflict in
            "\(groupKey(for: conflict))|\(conflict.targetID.uuidString)"
        }
        let entities = grouped.map { _, items -> EntityGroup in
            let first = items[0]
            return EntityGroup(
                id: "\(groupKey(for: first))|\(first.targetID.uuidString)",
                title: first.entityTitle.isEmpty ? first.remoteEntityTitle : first.entityTitle,
                meta: first.entityMeta.isEmpty ? first.remoteEntityMeta : first.entityMeta,
                items: items
            )
        }
        return order.compactMap { key in
            let matches = entities.filter { $0.id.hasPrefix("\(key)|") }.sorted { $0.id < $1.id }
            guard !matches.isEmpty else { return nil }
            return TypeGroup(id: key, title: groupTitle(for: key), entities: matches)
        }
    }

    private func groupKey(for conflict: SyncConflict) -> String {
        switch conflict.target {
        case .record: return "record"
        case .category: return "category"
        case .bank: return "bank"
        case .deposit: return "deposit"
        case .salary: return "salary"
        case .bonus: return "bonus"
        case .budget: return "budget"
        case .budgetSettings: return "budgetSettings"
        case .payrollSettings: return "payrollSettings"
        }
    }

    private func groupTitle(for key: String) -> String {
        switch key {
        case "record": return L10n.Sync.compareRecords
        case "category": return L10n.Common.category
        case "bank": return L10n.Assets.bank
        case "deposit": return L10n.Sync.compareDeposits
        case "salary": return L10n.Assets.salary
        case "bonus": return L10n.Assets.bonus
        case "budget": return L10n.Assets.budget
        case "budgetSettings": return "预算设置"
        case "payrollSettings": return "工资设置"
        default: return key
        }
    }

    private var remoteDeviceName: String {
        report.remoteDeviceName.isEmpty ? report.remotePlatform.displayName : report.remoteDeviceName
    }

    private var allLocal: Bool {
        !report.conflicts.isEmpty && report.conflicts.allSatisfy { choices[$0.id] != true }
    }

    private var allRemote: Bool {
        !report.conflicts.isEmpty && report.conflicts.allSatisfy { choices[$0.id] == true }
    }

    private func setAll(_ remote: Bool) {
        choices = Dictionary(uniqueKeysWithValues: report.conflicts.map { ($0.id, remote) })
    }

    private func platformChip(_ text: String, color: Color, selected: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(selected ? .white : color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(height: 24)
            .background(selected ? color : color.opacity(0.12), in: Capsule())
    }

    private func entityCard(_ entity: EntityGroup) -> some View {
        let hasRemoteDelete = entity.items.contains { $0.field == "删除" && choices[$0.id] == true }
        let preview = preview(for: entity)
        let title = preview.title.isEmpty ? (entity.title.isEmpty ? (entity.items.first?.label ?? "同步数据") : entity.title) : preview.title
        let meta = preview.meta.isEmpty ? entity.meta : preview.meta

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 8) {
                    Text(title)
                        .font(AppFont.important)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                        .frame(height: 22, alignment: .leading)
                    if hasRemoteDelete {
                        Text(L10n.Common.delete)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Theme.expense, in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
                Text(meta)
                    .font(AppFont.secondary)
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: 18, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 9) {
                ForEach(entity.items) { conflict in
                    conflictField(conflict)
                }
            }
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        }
    }

    private func conflictField(_ conflict: SyncConflict) -> some View {
        let remoteSelected = choices[conflict.id] ?? false
        let isDelete = conflict.field == "删除"
        let current = remoteSelected ? conflict.remote : conflict.local
        let localTitle = "\(isDelete ? L10n.Common.keep : L10n.Sync.conflictLocal)(\(conflict.localPlatform.displayName))"
        let remoteTitle = "\(isDelete ? L10n.Common.delete : L10n.Sync.conflictRemote)(\(remoteDeviceName))"

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(conflict.field)
                    .font(AppFont.smallMedium)
                    .foregroundStyle(Theme.text3)
                Text(L10n.Sync.conflictConflicting)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.expense)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Theme.expense.opacity(0.1), in: Capsule())
                Spacer(minLength: 0)
                if !isDelete {
                    Text(current.displayText)
                        .font(AppFont.small)
                        .foregroundStyle(Theme.text2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(height: 18, alignment: .trailing)
                }
            }

            HStack(spacing: 8) {
                choiceButton(title: localTitle, value: isDelete ? "" : displayText(conflict.local, field: conflict.field), selected: !remoteSelected, compact: isDelete) {
                    choices[conflict.id] = false
                }
                choiceButton(title: remoteTitle, value: isDelete ? "" : displayText(conflict.remote, field: conflict.field), selected: remoteSelected, compact: isDelete) {
                    choices[conflict.id] = true
                }
            }
        }
    }

    private func choiceButton(title: String, value: String, selected: Bool, compact: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: compact ? 0 : 3) {
                HStack(spacing: 4) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text(title)
                        .font(AppFont.smallMedium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                if !compact {
                    Text(value.isEmpty ? " " : value)
                        .font(AppFont.small)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(height: 15, alignment: .leading)
                }
            }
            .foregroundStyle(selected ? Theme.brand : Theme.text2)
            .padding(.horizontal, 9)
            .padding(.vertical, compact ? 6 : 7)
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 34 : 48, alignment: .leading)
            .background(selected ? Theme.brandSoft : Theme.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(selected ? Theme.brandBorder : Theme.border, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private func displayText(_ value: SyncConflictValue, field: String) -> String {
        guard case .text(let raw) = value else { return value.displayText }
        switch field {
        case "收入口径":
            return BudgetPreferences.IncomeMode(rawValue: raw)?.title ?? raw
        case "归属月":
            return SalaryTaxMonthMode(rawValue: raw)?.title ?? raw
        default:
            return raw
        }
    }

    private func preview(for entity: EntityGroup) -> (title: String, meta: String) {
        var values = entity.items.first?.localEntityValues ?? [:]
        for conflict in entity.items where choices[conflict.id] == true {
            guard let key = previewFieldKey(for: conflict.field), let value = conflict.remoteEntityValues[key] else {
                continue
            }
            values[key] = value
        }
        let type = entity.items.first.map { groupKey(for: $0) } ?? ""
        return formatPreview(type: type, values: values, fallback: (entity.title, entity.meta))
    }

    private func previewFieldKey(for field: String) -> String? {
        let keys: [String: String] = [
            "日期": "date", "金额": "amount", "类型": "typeRaw", "分类": "category",
            "子分类": "subCategory", "备注": "remark", "计入预算": "countInBudget",
            "名称": "name", "图标": "icon", "颜色": "colorHex", "排序": "order",
            "父分类": "parentName", "归档": "isArchived", "系统分类": "isSystem",
            "银行": "bankName", "银行ID": "bankSyncID", "本金": "amount", "起存日": "startDate", "存期": "years",
            "利率": "rate", "利息": "interest", "基本工资": "baseSalary",
            "加班费": "overtimePay", "一次性奖金": "oneTimeBonus",
            "五险一金": "socialInsurance", "个税": "tax", "税率": "taxRate",
            "奖金": "bonus"
        ]
        return keys[field]
    }

    private func formatPreview(
        type: String,
        values: [String: String],
        fallback: (title: String, meta: String)
    ) -> (title: String, meta: String) {
        guard !values.isEmpty else { return fallback }
        let amount = Double(values["amount"] ?? "") ?? 0
        let date = displayDate(values["date"] ?? values["startDate"] ?? "")
        switch type {
        case "record":
            let kind = values["typeRaw"] == "income" ? L10n.Common.income : L10n.Common.expense
            let meta = [values["category"], values["subCategory"], values["remark"]]
                .compactMap { $0 }
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: " / ")
            return ("账单 · \(date) · \(kind) \(displayMoney(amount))", meta)
        case "category":
            return ("分类 · \(values["name"] ?? "未命名")", values["parentName"].flatMap { $0.isEmpty ? nil : "父分类 \($0)" } ?? "顶级分类")
        case "bank":
            return ("银行 · \(values["name"] ?? "未命名")", "颜色 \(values["colorHex"].flatMap { $0.isEmpty ? nil : $0 } ?? "默认") · 排序 \(values["order"] ?? "0")")
        case "deposit":
            return ("存款 · \(values["bankName"] ?? "未命名银行")", "\(displayMoney(amount)) · 起存 \(date) · \(values["years"] ?? "0") 年")
        case "salary":
            let net = (Double(values["baseSalary"] ?? "") ?? 0) + (Double(values["overtimePay"] ?? "") ?? 0) + (Double(values["oneTimeBonus"] ?? "") ?? 0) - (Double(values["socialInsurance"] ?? "") ?? 0) - (Double(values["tax"] ?? "") ?? 0)
            return ("工资 · \(date)", "基本 \(displayMoney(Double(values["baseSalary"] ?? "") ?? 0)) · 实发 \(displayMoney(net))")
        case "bonus":
            return ("年终奖 · \(date)", "奖金 \(displayMoney(Double(values["bonus"] ?? "") ?? 0)) · 个税 \(displayMoney(Double(values["tax"] ?? "") ?? 0))")
        case "budget":
            return ("预算 · \(values["name"] ?? "未命名")", "金额 \(displayMoney(amount))")
        default:
            return fallback
        }
    }

    private func displayDate(_ raw: String) -> String {
        guard let date = ISO8601DateFormatter().date(from: raw) else { return raw }
        return date.formatted(date: .numeric, time: .omitted)
    }

    private func displayMoney(_ value: Double) -> String {
        String(format: "¥%.2f", value)
    }

}
