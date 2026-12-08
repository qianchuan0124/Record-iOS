import SwiftUI

struct SalaryDuplicateReviewView: View {
    @Environment(\.dismiss) private var dismiss
    let review: SalaryDuplicateReview
    let onCancel: () -> Void
    let onApply: ([String: DuplicateAction]) throws -> Void
    @State private var choices: [String: DuplicateAction]
    @State private var applyError: String?

    init(
        review: SalaryDuplicateReview,
        onCancel: @escaping () -> Void = {},
        onApply: @escaping ([String: DuplicateAction]) throws -> Void
    ) {
        self.review = review
        self.onCancel = onCancel
        self.onApply = onApply
        _choices = State(initialValue: Dictionary(
            uniqueKeysWithValues: review.groups.map { ($0.id, .keep) }
        ))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summaryCard

                    HStack(spacing: 8) {
                        bulkChip(L10n.Sync.salaryKeepAll, action: .keep)
                        bulkChip(L10n.Sync.salaryMergeAll, action: .merge)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 2)

                    ForEach(review.groups) { group in
                        groupCard(group)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
            .background(
                LinearGradient(
                    colors: [Theme.background, Theme.summaryFill, Theme.background],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
            )
            .navigationTitle(L10n.Sync.salaryDuplicateTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Common.cancel) {
                        onCancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.Sync.salaryApply) {
                        do {
                            try onApply(choices)
                            dismiss()
                        } catch {
                            applyError = error.localizedDescription
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .tint(Theme.brand)
        .interactiveDismissDisabled()
        .alert(
            L10n.Toast.saveFailed,
            isPresented: Binding(
                get: { applyError != nil },
                set: { if !$0 { applyError = nil } }
            )
        ) {
            Button(L10n.Common.close) { applyError = nil }
        } message: {
            Text(applyError ?? "")
        }
    }

    private var summaryCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.brand)
                .frame(width: 44, height: 44)
                .background(Theme.brandSoft, in: Circle())

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.Sync.salaryDuplicateMessage(review.groups.count))
                    .font(AppFont.secondaryMedium)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text("共 \(review.duplicateCount) 条可处理记录 · 每组可单独选择")
                    .font(AppFont.small)
                    .foregroundStyle(Theme.text3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.Sync.salaryKeepDesc)
                    Text(L10n.Sync.salaryMergeDesc)
                }
                .font(AppFont.small)
                .foregroundStyle(Theme.text2)
                .padding(.top, 3)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Theme.summaryGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Theme.summaryBorder, lineWidth: 1)
        }
    }

    private func groupCard(_ group: SalaryDuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Text(group.entity.label)
                    .font(AppFont.smallMedium)
                    .foregroundStyle(Theme.brand)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.brandSoft, in: Capsule())

                VStack(alignment: .leading, spacing: 3) {
                    Text(group.title)
                        .font(AppFont.important)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(group.subtitle)
                        .font(AppFont.small)
                        .foregroundStyle(Theme.text2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                Text("\(group.count) 条")
                    .font(AppFont.small)
                    .foregroundStyle(Theme.text3)
            }

            HStack(spacing: 7) {
                actionButton(group, action: .keep)
                actionButton(group, action: .merge)
            }
        }
        .padding(14)
        .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.025), radius: 8, y: 3)
    }

    private func actionButton(_ group: SalaryDuplicateGroup, action: DuplicateAction) -> some View {
        let selected = choices[group.id] == action
        let color: Color = Theme.brand
        return Button {
            choices[group.id] = action
        } label: {
            HStack(spacing: 4) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(action.title)
                    .font(AppFont.smallMedium)
            }
            .foregroundStyle(selected ? .white : Theme.text2)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(
                selected ? color : Theme.subtle,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(selected ? color.opacity(0.25) : Theme.border, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private func bulkChip(_ title: String, action: DuplicateAction) -> some View {
        let selected = !choices.isEmpty && choices.values.allSatisfy { $0 == action }
        let color: Color = Theme.brand
        return Button {
            choices = Dictionary(uniqueKeysWithValues: review.groups.map { ($0.id, action) })
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? .white : color)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(selected ? color : color.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
