import Foundation
import UIKit
import Observation

/// iCloud 备份 / 同步（双模式）
///
/// - 首选：用户在「iCloud 云盘」里选的文件夹（安全作用域书签），文件在「文件」App 可见
/// - 兜底：App 私有 iCloud 容器，仅在没有用户选择、且容器确实在 iCloud 上时启用
///
/// 相对旧实现的关键改动：
/// 1. 用户选过文件夹后，私有容器不再抢优先级（旧逻辑会覆盖用户选择，文件写进不可见容器）
/// 2. 选文件夹时校验是否真的在 iCloud 云盘，避免写进「我的 iPhone」后不同步
/// 3. 写入后回读校验，并把真实路径/字节数暴露出来，写失败不再静默
/// 4. 读写走 NSFileCoordinator，避免与 iCloud 同步冲突、冲突副本读不到
/// 5. 读远端失败时禁止写回，避免用空账本覆盖云端备份
@MainActor
@Observable
final class BackupService {
    static let shared = BackupService()

    private(set) var folderName: String?
    private(set) var lastSyncAt: Date?
    private(set) var lastError: String?
    private(set) var lastSummary: String?
    private(set) var isWorking = false
    /// 是否正在用 App 的 iCloud 容器自动备份
    private(set) var usingUbiquityContainer = false

    // MARK: - 诊断（文件到底写到哪了）
    /// 最近一次成功写入的真实路径
    private(set) var lastFilePath: String?
    /// 最近一次成功写入的字节数
    private(set) var lastByteCount: Int?
    /// 当前文件夹是否在 iCloud 云盘里
    private(set) var folderIsUbiquitous = false

    var isConfigured: Bool { folderURL != nil }

    private var folderURL: URL?
    private var debounceTask: Task<Void, Never>?
    /// 远端文件存在但读不出来（占位未下载/损坏/冲突）。在成功读到之前禁止自动写回。
    private var remoteUnreadable = false

    private let bookmarkKey = "syncFolderBookmark"
    private let lastSyncKey = "syncLastSyncAt"
    private let hadEntriesKey = "backup.hasEverHadEntries"
    private static let fileName = "7jizhang-backup.json"

    init() {
        restoreBookmark()
        lastSyncAt = UserDefaults.standard.object(forKey: lastSyncKey) as? Date
        // 数据变更 → 自动备份（防抖）
        LedgerStore.shared.onDataChanged = {
            Task { @MainActor in BackupService.shared.scheduleBackup() }
        }
        // 只有用户没选过文件夹时，才尝试 App 私有容器
        Task {
            guard folderURL == nil else { return }
            guard let docs = await Task.detached(priority: .utility, operation: { Self.ubiquityDocumentsURL() }).value else { return }
            // 容器不在 iCloud 上（或签名没拿到 capability）时不启用，否则会写进一个永不上传的目录。
            // 这里必须用严格判断：路径兜底只适用于用户手选的文件夹。
            guard FileManager.default.isUbiquitousItem(at: docs) else { return }
            folderURL = docs
            folderName = "iCloud 自动备份"
            usingUbiquityContainer = true
            folderIsUbiquitous = true
            lastSummary = "已连接，正在合并…"
            let state = await pullState(force: true)
            if case .failed = state { return }
            await backupNow()
        }
    }

    /// iCloud 容器的 Documents 目录（无 iCloud 权限或未登录 iCloud 时为 nil）
    private nonisolated static func ubiquityDocumentsURL() -> URL? {
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else { return nil }
        let docs = container.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        return docs
    }

    /// 是否真的位于 iCloud 云盘。
    /// isUbiquitousItem 是官方判断；个别系统/文件提供者下对目录会误报 false，用路径兜底。
    nonisolated static func isInICloud(_ url: URL) -> Bool {
        if FileManager.default.isUbiquitousItem(at: url) { return true }
        return url.path.contains("/Mobile Documents/")
    }

    // MARK: - 书签
    private func restoreBookmark() {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data,
                                 options: [.withoutUI],
                                 relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return }
        folderURL = url
        folderName = url.lastPathComponent
        folderIsUbiquitous = Self.isInICloud(url)
        if stale {
            let access = url.startAccessingSecurityScopedResource()
            if let fresh = try? url.bookmarkData() {
                UserDefaults.standard.set(fresh, forKey: bookmarkKey)
            }
            if access { url.stopAccessingSecurityScopedResource() }
        }
    }

    /// 用户选择了一个文件夹（文件选择器回调）
    func connect(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        // 关键校验：不是 iCloud 云盘就直接拒绝，避免“备份成功但不同步”
        guard Self.isInICloud(url) else {
            lastError = "这个文件夹不在 iCloud 云盘里（可能是「我的 iPhone」或其他网盘），写进去不会跨设备同步。请到「iCloud 云盘」下新建文件夹再选。"
            return
        }

        folderURL = url
        folderName = url.lastPathComponent
        usingUbiquityContainer = false
        folderIsUbiquitous = true
        lastSummary = "已连接，正在合并…"

        do {
            // iOS 上创建书签不需要（也不该用）.withSecurityScope，那是 macOS App Sandbox 的语义
            let data = try url.bookmarkData()
            UserDefaults.standard.set(data, forKey: bookmarkKey)
            lastError = nil
        } catch {
            lastError = "文件夹已连接，但权限保存失败，下次打开 App 需重新选一次：\(error.localizedDescription)"
        }

        Task {
            // 拉取失败时不要继续备份，否则可能用空账本覆盖云端
            let state = await pullState(force: true)
            if case .failed = state { return }
            await backupNow()
        }
    }

    /// Surface non-backup errors (e.g. folder picker failure) in the same red banner.
    func note(_ message: String) {
        lastError = message
    }

    func disconnect() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        folderURL = nil
        folderName = nil
        usingUbiquityContainer = false
        lastSummary = nil
        lastError = nil
        lastFilePath = nil
        lastByteCount = nil
        folderIsUbiquitous = false
        remoteUnreadable = false
    }

    // MARK: - 编码
    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    // MARK: - 备份
    /// - Parameter userInitiated: 用户主动点「立即备份」时为 true，允许在远端暂时读不出来时强制覆盖
    @discardableResult
    func backupNow(userInitiated: Bool = false) async -> Bool {
        guard let folder = folderURL else {
            lastError = "还没有选择 iCloud 文件夹"
            return false
        }

        isWorking = true
        defer { isWorking = false }

        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }

        let payload = LedgerStore.shared.exportPayload()
        let fileURL = folder.appendingPathComponent(Self.fileName)
        let remoteExists = FileManager.default.fileExists(atPath: fileURL.path)

        // 保护 1：远端有文件但这次读不出来，且不是用户手动要求 —— 不写，避免覆盖更新的备份
        if remoteUnreadable && !userInitiated {
            lastError = "云端备份暂时读不出来（可能还在下载或已损坏），已暂停自动写入。可点「从 iCloud 恢复」重试。"
            lastSummary = "未写入"
            return false
        }

        // 保护 2：本机从来没记过账，而云端已有备份 —— 重装/换机还没恢复完，拒绝覆盖
        if payload.entries.isEmpty,
           !UserDefaults.standard.bool(forKey: hadEntriesKey),
           remoteExists {
            lastError = "本机账本为空，已拒绝覆盖云端备份，避免误清空。请先点「从 iCloud 恢复」。"
            lastSummary = "未写入"
            return false
        }

        do {
            let data = try Self.encoder.encode(payload)
            var coordError: NSError?
            var writeError: Error?
            let options: NSFileCoordinator.WritingOptions = remoteExists ? .forReplacing : []
            NSFileCoordinator().coordinate(writingItemAt: fileURL,
                                           options: options,
                                           error: &coordError) { target in
                do { try data.write(to: target, options: .atomic) } catch { writeError = error }
            }
            if let error = coordError { throw error }
            if let error = writeError { throw error }

            // 写完立即回读：iCloud 占位文件、权限、FileProvider 拒绝原子写，都会在这一步暴露
            let check = try Data(contentsOf: fileURL)
            guard check.count == data.count else {
                throw NSError(domain: "7jizhang.backup", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "写入后校验失败：文件大小不一致"])
            }

            if !payload.entries.isEmpty {
                UserDefaults.standard.set(true, forKey: hadEntriesKey)
            }
            remoteUnreadable = false
            lastFilePath = fileURL.path
            lastByteCount = check.count
            lastSyncAt = Date()
            UserDefaults.standard.set(lastSyncAt, forKey: lastSyncKey)
            lastSummary = "已备份 \(payload.entries.count) 笔 · \(max(1, check.count / 1024)) KB"
            lastError = nil
            return true
        } catch {
            lastError = "写入失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 记账后延迟 3 秒自动备份（避免连续操作时频繁写盘）
    func scheduleBackup() {
        guard folderURL != nil else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await self?.backupNow()
        }
    }

    // MARK: - 恢复 / 拉取
    enum PullState {
        case merged(String)
        case noRemoteFile
        case failed(String)
    }

    @discardableResult
    func pull(force: Bool = false) async -> String {
        switch await pullState(force: force) {
        case .merged(let message): return message
        case .noRemoteFile: return "iCloud 里还没有备份文件"
        case .failed(let message): return "读取失败：\(message)"
        }
    }

    @discardableResult
    func pullState(force: Bool = false) async -> PullState {
        guard let folder = folderURL else { return .failed("还没有选择 iCloud 文件夹") }
        isWorking = true
        defer { isWorking = false }

        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }

        let wasEmpty = LedgerStore.shared.entries.isEmpty

        switch readRemote(in: folder) {
        case .failed(let message):
            // 关键：读失败绝不写回，否则会把云端唯一备份覆盖成空账本
            remoteUnreadable = true
            lastError = "读取失败：\(message)"
            lastSummary = "已停止写入，避免清空云端备份"
            return .failed(message)

        case .noFile:
            remoteUnreadable = false
            lastError = nil
            lastSummary = "iCloud 里还没有备份文件"
            return .noRemoteFile

        case .payload(let payload):
            remoteUnreadable = false
            if !force, let last = lastSyncAt, payload.exportedAt <= last, !wasEmpty {
                lastSummary = "已是最新"
                return .merged("已是最新")
            }

            let merged = LedgerStore.shared.mergeRemote(payload)
            // 新装设备首次恢复时，把余额也带过来
            if wasEmpty, !payload.balances.isEmpty {
                Accounts.shared.importBalances(payload.balances)
                if let cards = payload.bankCards { Accounts.shared.restoreCards(cards) }
                LedgerStore.shared.confirmBalanceBaseline()
            }
            if !payload.entries.isEmpty {
                UserDefaults.standard.set(true, forKey: hadEntriesKey)
            }

            lastSyncAt = Date()
            UserDefaults.standard.set(lastSyncAt, forKey: lastSyncKey)
            lastError = nil
            let message = "已合并：新增 \(merged.added) · 更新 \(merged.updated) · 移除 \(merged.removed)"
            lastSummary = message
            return .merged(message)
        }
    }

    private enum ReadResult {
        case payload(SyncPayload)
        case noFile
        case failed(String)
    }

    /// 读取远端备份：协调访问 + 触发 iCloud 下载，并把“没文件”和“读失败”分开
    private func readRemote(in folder: URL) -> ReadResult {
        let url = folder.appendingPathComponent(Self.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return .noFile }

        // 占位文件：内容还在云端，先触发下载。协调读取会等它落地
        if FileManager.default.isUbiquitousItem(at: url),
           let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
           values.ubiquitousItemDownloadingStatus != .current {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }

        var coordError: NSError?
        var result: ReadResult = .failed("读取失败")
        NSFileCoordinator().coordinate(readingItemAt: url,
                                       options: [.withoutChanges],
                                       error: &coordError) { target in
            do {
                let data = try Data(contentsOf: target)
                guard !data.isEmpty else {
                    result = .failed("备份文件是空的")
                    return
                }
                result = .payload(try Self.decoder.decode(SyncPayload.self, from: data))
            } catch {
                result = .failed(error.localizedDescription)
            }
        }
        if let error = coordError { return .failed(error.localizedDescription) }
        return result
    }

    /// App 回到前台时拉取（静默）
    func pullIfNeeded() {
        guard folderURL != nil else { return }
        Task { _ = await pull(force: false) }
    }
}
