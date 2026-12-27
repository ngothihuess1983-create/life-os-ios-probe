import SwiftUI
import UniformTypeIdentifiers

/// M3 Import & Local Backup workbench backed by `BillCSVImporter` and `LedgerBackupService` (strictly local, zero iCloud).
struct ImportBackupView: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme

    // CSV import state
    @State private var showCSVImporter = false
    @State private var lastCSVData: Data?
    @State private var csvPreview: CSVImportPreview?
    @State private var csvCommitReport: CSVImportCommitReport?
    @State private var selectedAccountId: String = ""
    @State private var csvError: String?
    @State private var csvBusy = false
    @State private var csvRequestGen: UInt64 = 0

    // Local JSON backup / restore state
    @State private var localBackups: [URL] = []
    @State private var exportedURL: URL?
    @State private var showBackupImporter = false
    @State private var pendingBackupData: Data?
    @State private var pendingBackupName: String?
    @State private var pendingBackupBaseline: LedgerSnapshot?
    @State private var backupInspection: BackupInspectionReport?
    @State private var backupRestoreResult: BackupRestoreResult?
    @State private var backupMessage: String?
    @State private var backupError: String?
    @State private var backupBusy = false
    @State private var backupRequestGen: UInt64 = 0
    @State private var confirmRestore = false
    @State private var showAllPreviewRows = false

    private var activeCNYAccounts: [LedgerAccount] {
        model.ledger.accounts.filter { !$0.archived && $0.currency == .CNY }
    }

    private var hasValidSelectedAccount: Bool {
        activeCNYAccounts.contains { $0.id == selectedAccountId }
    }

    private var accountNameById: [String: String] {
        Dictionary(uniqueKeysWithValues: model.ledger.accounts.map { ($0.id, $0.name) })
    }

    private func loadBackups() {
        localBackups = LedgerBackupService.listLocalBackups()
    }

    private func recomputeCSVPreview(data: Data) {
        csvRequestGen &+= 1
        let gen = csvRequestGen
        csvBusy = true
        csvError = nil
        csvPreview = nil
        let snapshot = model.ledger
        let preferredAccount = selectedAccountId.isEmpty ? nil : selectedAccountId
        Task {
            defer {
                if csvRequestGen == gen { csvBusy = false }
            }
            do {
                let preview = try await Task.detached(priority: .userInitiated) {
                    try BillCSVImporter.preview(data: data, snapshot: snapshot, defaultAccountId: preferredAccount)
                }.value
                guard csvRequestGen == gen else { return }
                csvPreview = preview
            } catch {
                guard csvRequestGen == gen else { return }
                csvError = error.localizedDescription
            }
        }
    }

    private func handleCSVFile(_ result: Result<URL, Error>) {
        csvRequestGen &+= 1
        let gen = csvRequestGen
        csvError = nil
        csvCommitReport = nil
        csvPreview = nil
        lastCSVData = nil
        switch result {
        case .failure(let err):
            csvError = err.localizedDescription
        case .success(let url):
            csvBusy = true
            let snapshot = model.ledger
            let preferredAccount = selectedAccountId.isEmpty ? nil : selectedAccountId
            Task {
                defer {
                    if csvRequestGen == gen { csvBusy = false }
                }
                do {
                    let data = try await Task.detached(priority: .userInitiated) {
                        let granted = url.startAccessingSecurityScopedResource()
                        defer { if granted { url.stopAccessingSecurityScopedResource() } }
                        return try Data(contentsOf: url)
                    }.value
                    let preview = try await Task.detached(priority: .userInitiated) {
                        try BillCSVImporter.preview(data: data, snapshot: snapshot, defaultAccountId: preferredAccount)
                    }.value
                    guard csvRequestGen == gen else { return }
                    lastCSVData = data
                    csvPreview = preview
                } catch {
                    guard csvRequestGen == gen else { return }
                    csvError = error.localizedDescription
                }
            }
        }
    }

    private func commitCSVPreview() {
        guard let preview = csvPreview else { return }
        csvBusy = true
        csvError = nil
        let targetAcc = selectedAccountId.isEmpty ? nil : selectedAccountId
        Task {
            defer { csvBusy = false }
            do {
                let report = try await Task.detached(priority: .userInitiated) {
                    try BillCSVImporter.commit(preview, into: ProbeStore.shared, defaultAccountId: targetAcc)
                }.value
                csvCommitReport = report
                csvPreview = nil
                lastCSVData = nil
                model.reload(sync: true)
            } catch {
                csvError = error.localizedDescription
            }
        }
    }

    private func createLocalBackup() {
        backupBusy = true
        backupError = nil
        backupMessage = nil
        Task {
            defer { backupBusy = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try LedgerBackupService.writeLocalBackupFile(from: ProbeStore.shared, originId: ProbeStore.shared.originId)
                }.value
                exportedURL = url
                backupMessage = "已导出本机备份：\(url.lastPathComponent)（已排除 iCloud，不含自定义本地头像原图）"
                loadBackups()
            } catch {
                backupError = error.localizedDescription
            }
        }
    }

    private func inspectBackupURL(_ url: URL, securityScoped: Bool) {
        backupRequestGen &+= 1
        let gen = backupRequestGen
        backupError = nil
        backupMessage = nil
        backupRestoreResult = nil
        pendingBackupData = nil
        pendingBackupName = nil
        pendingBackupBaseline = nil
        backupInspection = nil
        backupBusy = true
        let snapshot = model.ledger
        let fileName = url.lastPathComponent
        Task {
            defer {
                if backupRequestGen == gen { backupBusy = false }
            }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    let granted = securityScoped ? url.startAccessingSecurityScopedResource() : false
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    return try Data(contentsOf: url)
                }.value
                let report = await Task.detached(priority: .userInitiated) {
                    LedgerBackupService.inspect(data: data, against: snapshot)
                }.value
                guard backupRequestGen == gen else { return }
                pendingBackupData = data
                pendingBackupName = fileName
                pendingBackupBaseline = snapshot
                backupInspection = report
            } catch {
                guard backupRequestGen == gen else { return }
                backupError = error.localizedDescription
            }
        }
    }

    private func performRestore() {
        guard let data = pendingBackupData, let baseline = pendingBackupBaseline else { return }
        backupBusy = true
        backupError = nil
        Task {
            defer { backupBusy = false }
            do {
                let res = try await Task.detached(priority: .userInitiated) {
                    try LedgerBackupService.restore(data: data, into: ProbeStore.shared, expectedSnapshot: baseline)
                }.value
                backupRestoreResult = res
                pendingBackupData = nil
                pendingBackupName = nil
                pendingBackupBaseline = nil
                backupInspection = nil
                model.reload(sync: true)
            } catch JournalError.stale {
                pendingBackupData = nil
                pendingBackupName = nil
                pendingBackupBaseline = nil
                backupInspection = nil
                backupError = "预演后本地账本已有新的同步或修改，为防覆盖最新记录已终止恢复，请重新点击备份文件校验。"
                model.reload()
            } catch {
                backupError = error.localizedDescription
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                csvImportCard
                localBackupCard
                restoreCard
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
        .background(Desk())
        .navigationTitle("导入与本地备份")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loadBackups()
            if !hasValidSelectedAccount, let first = activeCNYAccounts.first {
                selectedAccountId = first.id
            }
        }
        .onChange(of: activeCNYAccounts.map(\.id)) { _, validIds in
            if validIds.isEmpty {
                selectedAccountId = ""
                csvPreview = nil
                lastCSVData = nil
            } else if !validIds.contains(selectedAccountId) {
                selectedAccountId = validIds[0]
            }
        }
        .onChange(of: selectedAccountId) { oldValue, newValue in
            guard oldValue != newValue else { return }
            if let cachedData = lastCSVData {
                recomputeCSVPreview(data: cachedData)
            } else {
                csvPreview = nil
            }
        }
        .fileImporter(
            isPresented: $showCSVImporter,
            allowedContentTypes: [.commaSeparatedText, .plainText],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let first = urls.first { handleCSVFile(.success(first)) }
            case .failure(let err):
                handleCSVFile(.failure(err))
            }
        }
        .fileImporter(
            isPresented: $showBackupImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let first = urls.first { inspectBackupURL(first, securityScoped: true) }
            case .failure(let err):
                backupRequestGen &+= 1
                pendingBackupData = nil
                pendingBackupName = nil
                backupInspection = nil
                backupError = err.localizedDescription
            }
        }
        .confirmationDialog("确认从备份恢复账本？", isPresented: $confirmRestore) {
            Button("确认恢复并合并") { performRestore() }
        } message: {
            if let inspection = backupInspection {
                Text("文件：\(pendingBackupName ?? "所选备份")\n预计新增 \(inspection.newAccountCount) 账户、\(inspection.newEntryCount) 流水、\(inspection.newRuleCount) 周期，更新 \(inspection.updatedCount) 项。全程单事务原子执行，失败则原库 100% 不变。")
            } else {
                Text("恢复前已通过 SHA-256 与全量内存预演校验，若遇任何异常原库保持 100% 不变。")
            }
        }
    }

    private var csvImportCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("微信 / 支付宝 CSV 账单导入", systemImage: "doc.text.magnifyingglass")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text("幂等去重")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(PaperPalette.blueInk(scheme).opacity(0.14), in: Capsule())
                    .foregroundStyle(PaperPalette.blueInk(scheme))
            }

            Text("支持微信支付（UTF-8）与支付宝（UTF-8 / GB18030）官方导出明细。自动跳过已退款/关闭订单与重复单号，采用整数分精确解析。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if activeCNYAccounts.isEmpty {
                Text("暂无活跃人民币账户，请先在钱包建卡后再导入。")
                    .font(.caption)
                    .foregroundStyle(PaperPalette.accent(scheme))
                Button("一键建好常用钱包") { model.seedDefaultAccounts() }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
            } else {
                Picker("默认入账账户（未匹配支付方式时）", selection: $selectedAccountId) {
                    ForEach(activeCNYAccounts) { acc in
                        Text(acc.name).tag(acc.id)
                    }
                }
                .pickerStyle(.menu)
                .disabled(csvBusy)

                Button {
                    showCSVImporter = true
                } label: {
                    Label(csvBusy ? "正在解析…" : "选择 CSV 账单文件", systemImage: "folder.badge.plus")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .disabled(csvBusy || !hasValidSelectedAccount)
            }

            if let err = csvError {
                Text(err).font(.caption).foregroundStyle(.red)
            }

            if let preview = csvPreview {
                VStack(alignment: .leading, spacing: 10) {
                    Divider().opacity(0.3)
                    HStack {
                        Text("预演：\(preview.source.displayName)")
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        if let s = preview.dateRangeStart, let e = preview.dateRangeEnd {
                            Text("\(s) ~ \(e)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack {
                        statPill("待导入", "\(preview.readyRows.count) 笔", PaperPalette.accent(scheme))
                        statPill("已去重", "\(preview.duplicateRows.count) 笔", PaperPalette.blueInk(scheme))
                        statPill("已忽略", "\(preview.skippedRows.count) 行", .secondary)
                    }

                    HStack {
                        Text("支出 \(LedgerFormat.money(preview.totalExpenseCents))")
                            .foregroundStyle(PaperPalette.accent(scheme))
                        Spacer()
                        Text("收入 \(LedgerFormat.money(preview.totalIncomeCents))")
                            .foregroundStyle(PaperPalette.sageInk(scheme))
                    }
                    .font(.caption.weight(.bold).monospacedDigit())

                    let accNames = accountNameById
                    let displayedRows = showAllPreviewRows ? preview.readyRows : Array(preview.readyRows.prefix(5))
                    ForEach(displayedRows) { row in
                        let srcName = accNames[row.accountId] ?? row.accountId
                        let dstName = row.targetAccountId.flatMap { accNames[$0] ?? $0 }
                        let accountRoute = dstName.map { "\(srcName) → \($0)" } ?? srcName
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(row.merchant.isEmpty ? row.category : row.merchant)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Text("\(row.businessDate) · \(LedgerFormat.entryTypeLabel(row.type)) · 入账：\(accountRoute)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(LedgerFormat.money(row.amountCents))
                                .font(.caption.weight(.bold).monospacedDigit())
                        }
                    }

                    if preview.readyRows.count > 5 {
                        Button(showAllPreviewRows ? "收起明细（仅看前 5 笔）" : "核对全部 \(preview.readyRows.count) 笔的入账账户") {
                            showAllPreviewRows.toggle()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PaperPalette.blueInk(scheme))
                    }

                    if !preview.warnings.isEmpty {
                        Text(preview.warnings.prefix(2).joined(separator: "\n"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 10) {
                        Button("取消") {
                            csvPreview = nil
                            lastCSVData = nil
                            showAllPreviewRows = false
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .disabled(csvBusy)
                        Button("确认导入 \(preview.readyRows.count) 笔") { commitCSVPreview() }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .disabled(preview.readyRows.isEmpty || csvBusy)
                    }
                }
            }

            if let report = csvCommitReport {
                VStack(alignment: .leading, spacing: 4) {
                    Text("导入完成（\(report.source.displayName)）")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(PaperPalette.sageInk(scheme))
                    Text("新增 \(report.importedCount) 笔 · 跳过重复 \(report.duplicateSkippedCount) 笔 · 失败 \(report.failedCount) 笔")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PaperPalette.sageInk(scheme).opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(16)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var localBackupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("本机全量 JSON 备份", systemImage: "externaldrive.badge.checkmark")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text("零 iCloud")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(PaperPalette.sageInk(scheme).opacity(0.14), in: Capsule())
                    .foregroundStyle(PaperPalette.sageInk(scheme))
            }

            Text("账本和备份仅保存在本机并排除系统云备份。换机或卸载前请手动导出分享；账户自定义头像原图需在相册保留。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    createLocalBackup()
                } label: {
                    Label(backupBusy ? "处理中…" : "生成本机备份", systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .disabled(backupBusy)

                if let url = exportedURL ?? localBackups.first {
                    ShareLink(item: url) {
                        Label("分享", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 44)
                    }
                    .lens()
                }
            }

            if let msg = backupMessage {
                Text(msg).font(.caption).foregroundStyle(PaperPalette.sageInk(scheme))
            }

            if !localBackups.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("本机已有副本（点按可校验恢复）")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    ForEach(localBackups.prefix(4), id: \.self) { url in
                        HStack {
                            Button {
                                inspectBackupURL(url, securityScoped: false)
                            } label: {
                                Label(url.lastPathComponent, systemImage: "doc.badge.gearshape")
                                    .font(.caption.monospacedDigit())
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            ShareLink(item: url) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.caption)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .padding(16)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var restoreCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("安全校验与恢复", systemImage: "shield.lefthalf.filled.badge.checkmark")
                .font(.subheadline.weight(.bold))

            Button {
                showBackupImporter = true
            } label: {
                Label("从文件选择备份 JSON 校验", systemImage: "doc.badge.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .disabled(backupBusy)

            if let err = backupError {
                Text(err).font(.caption).foregroundStyle(.red)
            }

            if let inspection = backupInspection {
                VStack(alignment: .leading, spacing: 8) {
                    Divider().opacity(0.3)
                    HStack {
                        Image(systemName: inspection.isValid ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(inspection.isValid ? PaperPalette.sageInk(scheme) : .red)
                        Text(inspection.isValid ? "SHA-256 与账本不变量校验通过" : "备份文件校验未通过（原库未动）")
                            .font(.caption.weight(.bold))
                    }
                    Text("包含：\(inspection.accountCount) 账户 · \(inspection.activeEntryCount) 有效流水 · \(inspection.ruleCount) 周期 · \(inspection.rateCount) 汇率")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if inspection.isValid {
                        Text("预计新增：\(inspection.newAccountCount) 账户、\(inspection.newEntryCount) 流水、\(inspection.newRuleCount) 周期；更新 \(inspection.updatedCount) 项")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !inspection.errors.isEmpty {
                        Text(inspection.errors.prefix(3).joined(separator: "\n"))
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                    if !inspection.warnings.isEmpty {
                        Text(inspection.warnings.prefix(2).joined(separator: "\n"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if inspection.isValid {
                        Button("开始恢复账本") { confirmRestore = true }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .disabled(backupBusy)
                    }
                }
            }

            if let restored = backupRestoreResult {
                Text("恢复成功：写入 \(restored.appliedAccounts) 账户、\(restored.appliedEntries) 流水、\(restored.appliedRules) 周期、\(restored.appliedRates) 汇率（跳过未变 \(restored.skippedUnchanged) 项）。")
                    .font(.caption)
                    .foregroundStyle(PaperPalette.sageInk(scheme))
            }
        }
        .padding(16)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func statPill(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(PaperPalette.drawerSurface(scheme), in: RoundedRectangle(cornerRadius: 10))
    }
}
