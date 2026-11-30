import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// iCloud 备份与同步
struct CloudBackupView: View {
    var _backup = State(wrappedValue: BackupService.shared)
    private var backup: BackupService { _backup.wrappedValue }
    var _store = State(wrappedValue: LedgerStore.shared)
    private var store: LedgerStore { _store.wrappedValue }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                statusCard
                if backup.isConfigured { actionsCard } else { setupCard }
                howItWorks
                Color.clear.frame(height: 40)
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .background(AppBackground())
        .navigationTitle("iCloud 备份")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - 状态
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "icloud.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.brand)
                VStack(alignment: .leading, spacing: 2) {
                    Text(backup.isConfigured ? "已连接" : "未设置")
                        .font(.system(size: 15, weight: .semibold))
                    Text(backup.isConfigured
                         ? (backup.folderName ?? "")
                         : "备份到你自己的 iCloud Drive")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if backup.isWorking { ProgressView().controlSize(.small) }
            }

            if let t = backup.lastSyncAt {
                Text("上次同步 \(t.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if let msg = backup.lastSummary {
                Text(msg)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.mint)
            }
            if let err = backup.lastError {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if backup.isConfigured {
                // 诊断：文件到底写到了哪里。长按可复制，便于确认是不是写进了看不见的容器。
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: backup.folderIsUbiquitous ? "checkmark.icloud.fill" : "xmark.icloud")
                            .font(.system(size: 9))
                        Text(backup.folderIsUbiquitous ? "iCloud 云盘" : "不在 iCloud 云盘，不会同步")
                            .font(.system(size: 9))
                        if let bytes = backup.lastByteCount {
                            Text("· \(bytes) B")
                                .font(.system(size: 9, design: .monospaced))
                        }
                        Spacer()
                    }
                    .foregroundStyle(backup.folderIsUbiquitous ? Theme.mint : Theme.danger)

                    Text(backup.lastFilePath ?? "尚未成功写入")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            HStack(spacing: 10) {
                statBox("本机账目", "\(store.entries.count)")
                statBox("银行卡", "\(Accounts.shared.cards.count)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassEffect(.regular.tint(Theme.brand.opacity(0.12)), in: .rect(cornerRadius: 24))
    }

    private func statBox(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 15, weight: .semibold, design: .rounded))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8).padding(.horizontal, 10)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 12))
    }

    // MARK: - 设置步骤
    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("怎么设置（30 秒）")
                .font(.system(size: 13, weight: .semibold))

            step(1, "点下方按钮，选择「iCloud 云盘」里的一个文件夹（建议新建「7记账」）")
            step(2, "选好后立刻备份一次，之后每次记账都会自动上传")
            step(3, "换手机时，在新手机上重新选同一个文件夹，账目自动恢复")

            Button {
                FolderPickerPresenter.shared.present { url in backup.connect(url) }
            } label: {
                HStack {
                    Image(systemName: "folder.badge.plus")
                    Text("选择 iCloud 文件夹")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .opacity(0.35)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 14).padding(.vertical, 12)
                .glassEffect(.regular.tint(Theme.brand.opacity(0.18)), in: .rect(cornerRadius: 16))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    private var actionsCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    Task { await backup.backupNow(userInitiated: true) }
                } label: {
                    Label("立即备份", systemImage: "arrow.up.to.line")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .glassEffect(.regular.tint(Theme.brand.opacity(0.18)).interactive(), in: .rect(cornerRadius: 14))
                }
                .buttonStyle(.plain)

                Button {
                    Task { await backup.pull(force: true) }
                } label: {
                    Label("从 iCloud 恢复", systemImage: "arrow.down.to.line")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .glassEffect(.regular.tint(Theme.mint.opacity(0.18)).interactive(), in: .rect(cornerRadius: 14))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 16) {
                Button("更换文件夹") { FolderPickerPresenter.shared.present { url in backup.connect(url) } }
                Button("断开") { backup.disconnect() }
                    .foregroundStyle(Theme.danger)
                Spacer()
            }
            .font(.system(size: 11))
            .buttonStyle(.plain)
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    // MARK: - 说明
    private var howItWorks: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("同步规则")
                .font(.system(size: 12, weight: .semibold))
            bullet("备份文件：7jizhang-backup.json，就在你选的文件夹里")
            bullet("同一笔账按修改时间取最新，不会重复")
            bullet("删除的账目会在所有设备上一起删除，不会复活")
            bullet("换手机后余额也会一并恢复")
            Text("说明：签名带 iCloud 权限时自动用 App 的 iCloud 容器备份，无需选文件夹；没有权限时手动选一个 iCloud 云盘文件夹，文件同样存在 iCloud Drive 里自动同步。")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 15, height: 15)
                .background(Theme.brand.opacity(0.8), in: .circle)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func bullet(_ t: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Circle().fill(.secondary.opacity(0.5)).frame(width: 3, height: 3).padding(.top, 6)
            Text(t).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 文件夹选择器：直接用 UIKit 弹出系统文档选择器。
/// 之前用 SwiftUI sheet 包裹时，选中后回调/关闭不稳定（选了没反应），改走原生呈现。
@MainActor
final class FolderPickerPresenter: NSObject, UIDocumentPickerDelegate {
    static let shared = FolderPickerPresenter()
    private var onPick: ((URL) -> Void)?
    private var handled = false

    func present(onPick: @escaping (URL) -> Void) {
        self.onPick = onPick
        handled = false
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
              var top = window.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        top.present(picker, animated: true)
    }

    private func finish(_ controller: UIDocumentPickerViewController, url: URL?) {
        guard !handled else { return }
        handled = true
        let callback = onPick
        onPick = nil
        // 先关选择器，再回调连接，避免回调里的同步操作挡住关闭动画
        controller.dismiss(animated: true) {
            if let url { callback?(url) }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        finish(controller, url: urls.first)
    }

    // 旧版单选回调兜底（部分系统版本只走这个）
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentAt url: URL) {
        finish(controller, url: url)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(controller, url: nil)
    }
}

/// 灵动岛诊断详情
struct IslandDiagnosticsView: View {
    var _liveActivity = State(wrappedValue: LiveActivityController.shared)
    private var liveActivity: LiveActivityController { _liveActivity.wrappedValue }

    var body: some View {
        let d = liveActivity.diagnostics()
        ScrollView {
            VStack(spacing: 16) {
                summary(d)
                rows(d)
                explains
                Color.clear.frame(height: 40)
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .background(AppBackground())
        .navigationTitle("灵动岛诊断")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func summary(_ d: LiveActivityController.Diagnostics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: d.verdict == "配置正常" ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(d.verdict == "配置正常" ? Theme.mint : Theme.warm)
                Text(d.verdict)
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let ok = d.lastResult {
                Text("最近创建：\(ok)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassEffect(.regular.tint((d.verdict == "配置正常" ? Theme.mint : Theme.warm).opacity(0.12)),
                     in: .rect(cornerRadius: 22))
    }

    private func rows(_ d: LiveActivityController.Diagnostics) -> some View {
        VStack(spacing: 0) {
            row("系统实时活动", d.systemEnabled ? "已允许" : "未允许", d.systemEnabled)
            Divider().padding(.leading, 12).opacity(0.3)
            row("App 内开关", d.userEnabled ? "开启" : "关闭", d.userEnabled)
            Divider().padding(.leading, 12).opacity(0.3)
            row("灵动岛扩展",
                d.extensionInstalled ? (d.widgetBundleIDs.first ?? "已安装") : "缺失（无扩展版本）",
                d.extensionInstalled)
            Divider().padding(.leading, 12).opacity(0.3)
            row("Bundle ID 匹配", d.prefixMatched ? "匹配" : "不匹配", d.prefixMatched)
            Divider().padding(.leading, 12).opacity(0.3)
            row("当前活动数", "\(d.activeCount)", d.activeCount >= 0)
            if let err = d.lastError {
                Divider().padding(.leading, 12).opacity(0.3)
                HStack(alignment: .top, spacing: 8) {
                    Text("最近失败").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(err)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.danger)
                        .multilineTextAlignment(.trailing)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    private func row(_ title: String, _ value: String, _ ok: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(ok ? Theme.mint : Theme.danger)
            Text(title).font(.system(size: 12))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    private var explains: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("为什么要点开才看得到大卡片？")
                .font(.system(size: 12, weight: .semibold))
            Text("iOS 规定 App 不能主动展开灵动岛，只有用户长按才会展开。所以记账完成后：灵动岛先显示「分类图标 + 金额」的紧凑形态，长按可看到金额、分类、商户、余额、时间的完整卡片；锁屏上也会出现完整卡片。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("如果显示异常，先检查：设置 → 7记账 → 实时活动 → 允许。")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }
}
