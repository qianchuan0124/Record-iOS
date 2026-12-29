import SwiftUI
import SwiftData

struct PendingBillsReviewView: View {
    @Environment(\.modelContext) private var context
    @Environment(PendingBillStore.self) private var pendingStore
    @Environment(ToastCenter.self) private var toast
    @Query(sort: \CategoryItem.order) private var categories: [CategoryItem]

    @State private var draft: [PendingBill]
    @State private var showClearConfirm = false
    private let originalIDs: [UUID]
    private let onClose: () -> Void

    init(items: [PendingBill], onClose: @escaping () -> Void = {}) {
        _draft = State(initialValue: items)
        originalIDs = items.map(\.id)
        self.onClose = onClose
    }

    private var validItems: [PendingBill] {
        draft.filter { $0.amount > 0 }
    }

    var body: some View {
        NavigationStack {
            Group {
                if draft.isEmpty {
                    VStack {
                        Spacer(minLength: 0)
                        EmptyHint(text: L10n.Pending.empty)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            Text(L10n.Pending.subtitle)
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.text3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 2)

                            ForEach($draft) { $item in
                                PendingBillCard(
                                    item: $item,
                                    categories: categories,
                                    onDelete: { remove(item.id) },
                                    onCategoryChanged: { updated in
                                        CategoryLearningStore.shared.learn(
                                            remark: updated.remark,
                                            category: updated.category,
                                            subCategory: updated.subCategory
                                        )
                                    }
                                )
                            }

                            Text(L10n.Pending.tip)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.text3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 2)
                                .padding(.top, 2)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 16)
                    }
                    .scrollIndicators(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        KeyboardDismissal.dismiss()
                    }
                }
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(L10n.Pending.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(L10n.Common.done) {
                        KeyboardDismissal.dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Common.cancel) {
                        saveDraft()
                        onClose()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Text(L10n.Pending.clear)
                    }
                    .disabled(!pendingStore.hasPending)
                }
            }
            .alert(L10n.Pending.clearConfirm, isPresented: $showClearConfirm) {
                Button(L10n.Common.cancel, role: .cancel) {}
                Button(L10n.Pending.clear, role: .destructive) {
                    clearAll()
                }
            } message: {
                Text(L10n.Pending.clearMessage(pendingStore.count))
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !draft.isEmpty {
                    confirmBar
                }
            }
        }
    }

    private var confirmBar: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                confirm()
            } label: {
                Text(L10n.Pending.confirm(validItems.count))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(validItems.isEmpty)
            .opacity(validItems.isEmpty ? 0.4 : 1)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(Theme.background)
    }

    private func remove(_ id: UUID) {
        draft.removeAll { $0.id == id }
        pendingStore.remove(ids: [id])
        toast.show(L10n.Pending.deleted)
    }

    private func saveDraft() {
        pendingStore.update(draft)
    }

    private func clearAll() {
        pendingStore.remove(ids: pendingStore.items.map(\.id))
        toast.show(L10n.Pending.cleared)
        onClose()
    }

    private func confirm() {
        let items = validItems
        guard !items.isEmpty else { return }

        let existing = (try? context.fetch(FetchDescriptor<RecordItem>())) ?? []
        let existingPreciseKeys = Set(existing.map {
            duplicateKey(
                date: $0.date,
                type: $0.type,
                amount: $0.amount,
                category: $0.category,
                subCategory: $0.subCategory,
                remark: $0.remark
            )
        })
        let existingDateOnlyDays = Set(existing.filter { isDateOnly($0.date) }.map {
            dayDuplicateKey(
                date: $0.date,
                type: $0.type,
                amount: $0.amount,
                category: $0.category,
                subCategory: $0.subCategory,
                remark: $0.remark
            )
        })
        let existingDays = Set(existing.map {
            dayDuplicateKey(
                date: $0.date,
                type: $0.type,
                amount: $0.amount,
                category: $0.category,
                subCategory: $0.subCategory,
                remark: $0.remark
            )
        })
        let newItems = items.filter { item in
            let category = item.category.isEmpty ? "其他" : item.category
            let subCategory = item.subCategory.isEmpty ? "其他" : item.subCategory
            let precise = duplicateKey(
                date: item.date,
                type: item.type,
                amount: item.amount,
                category: category,
                subCategory: subCategory,
                remark: item.remark
            )
            if existingPreciseKeys.contains(precise) { return false }
            let day = dayDuplicateKey(
                date: item.date,
                type: item.type,
                amount: item.amount,
                category: category,
                subCategory: subCategory,
                remark: item.remark
            )
            if isDateOnly(item.date) {
                return !existingDays.contains(day)
            }
            return !existingDateOnlyDays.contains(day)
        }
        let skipped = items.count - newItems.count

        for item in newItems {
            context.insert(RecordItem(
                date: item.date,
                amount: item.amount,
                type: item.type,
                category: item.category.isEmpty ? "其他" : item.category,
                subCategory: item.subCategory.isEmpty ? "其他" : item.subCategory,
                remark: item.remark,
                countInBudget: item.type == .expense
            ))
        }

        do {
            try context.save()
            pendingStore.remove(ids: originalIDs)
            if newItems.isEmpty, skipped > 0 {
                toast.show(L10n.Pending.skipped(skipped))
            } else if skipped > 0 {
                toast.show(L10n.Pending.addedSkipped(newItems.count, skipped))
            } else {
                toast.show(L10n.Pending.added(newItems.count))
            }
            onClose()
        } catch {
            toast.show(L10n.Pending.addFailed, style: .error)
        }
    }

    private func duplicateKey(
        date: Date,
        type: RecordType,
        amount: Double,
        category: String,
        subCategory: String,
        remark: String
    ) -> String {
        let minute = Int(date.timeIntervalSince1970 / 60)
        return key(
            time: String(minute),
            type: type,
            amount: amount,
            category: category,
            subCategory: subCategory,
            remark: remark
        )
    }

    private func dayDuplicateKey(
        date: Date,
        type: RecordType,
        amount: Double,
        category: String,
        subCategory: String,
        remark: String
    ) -> String {
        let day = Calendar.current.startOfDay(for: date).timeIntervalSince1970
        return key(
            time: String(Int(day)),
            type: type,
            amount: amount,
            category: category,
            subCategory: subCategory,
            remark: remark
        )
    }

    private func key(
        time: String,
        type: RecordType,
        amount: Double,
        category: String,
        subCategory: String,
        remark: String
    ) -> String {
        [
            time,
            type.rawValue,
            String(Int((amount * 100).rounded())),
            normalized(category),
            normalized(subCategory),
            normalized(remark)
        ].joined(separator: "|")
    }

    private func isDateOnly(_ date: Date) -> Bool {
        let components = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return (components.hour ?? 0) == 0 &&
            (components.minute ?? 0) == 0 &&
            (components.second ?? 0) == 0
    }

    private func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

private struct PendingBillCard: View {
    @Binding var item: PendingBill
    let categories: [CategoryItem]
    let onDelete: () -> Void
    let onCategoryChanged: (PendingBill) -> Void

    private var parentCategories: [CategoryItem] {
        categories.filter { $0.parentName == nil && !$0.isArchived }
    }

    private var subcategories: [CategoryItem] {
        categories.filter { $0.parentName == item.category && !$0.isArchived }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                DatePicker(
                    L10n.Pending.time,
                    selection: $item.date,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .environment(\.locale, Locale(identifier: "zh_CN"))

                Spacer(minLength: 4)

                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.expense)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Text(L10n.Pending.amount)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text3)

                Spacer(minLength: 4)

                TextField(L10n.Pending.amount, value: $item.amount, format: .number.precision(.fractionLength(2)))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 17, weight: .semibold))
                    .monospacedDigit()
                    .frame(width: 132)
                    .submitLabel(.done)
                    .onSubmit {
                        KeyboardDismissal.dismiss()
                    }
            }

            HStack(spacing: 8) {
                Menu {
                    ForEach(parentCategories) { category in
                        Button(category.name) {
                            var updated = item
                            updated.category = category.name
                            updated.subCategory = defaultSubcategory(for: category.name)
                            item = updated
                            onCategoryChanged(updated)
                        }
                    }
                } label: {
                    chip(item.category, icon: "line.3.horizontal.decrease")
                }
                .buttonStyle(.plain)

                if !subcategories.isEmpty {
                    Menu {
                        ForEach(subcategories) { category in
                            Button(category.name) {
                                var updated = item
                                updated.subCategory = category.name
                                item = updated
                                onCategoryChanged(updated)
                            }
                        }
                    } label: {
                        chip(item.subCategory, icon: "chevron.down")
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)
            }

            TextField(L10n.Pending.remark, text: $item.remark)
                .font(.system(size: 14))
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .submitLabel(.done)
                .onSubmit {
                    KeyboardDismissal.dismiss()
                }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        }
    }

    private func chip(_ title: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
            Image(systemName: icon)
                .font(.system(size: 8, weight: .semibold))
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Theme.text2)
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(Theme.subtle, in: Capsule())
    }

    private func defaultSubcategory(for category: String) -> String {
        categories.first { $0.parentName == category && !$0.isArchived }?.name ?? category
    }
}
