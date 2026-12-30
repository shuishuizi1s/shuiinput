import Foundation
import ShuiShuiLogic

/// Host-app-only manager for downloading, verifying, extracting, and switching the full offline
/// Rime lexicon pack hosted on GitHub Releases. The keyboard extension never imports or uses
/// this manager and remains strictly zero-network for lexicon loading.
@MainActor
final class OfflineLexiconPackManager: NSObject, ObservableObject {
    enum Status: Equatable {
        case idle
        case fetchingManifest
        case downloading(progress: Double, writtenBytes: Int64, totalBytes: Int64)
        case extracting(progress: Double)
        case failed(String)
    }

    static let releaseRepo = "shuishuizi1s/shuiinput"
    static let releaseTag = "lexicon-v1"
    private static let allowedHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]
    private static let minimumFreeSpaceBytes: Int64 = 120 * 1024 * 1024

    @Published private(set) var isFullPackInstalled: Bool = false
    @Published private(set) var activeTier: OfflineLexiconTier = .lite
    @Published private(set) var installedBytes: Int64 = 0
    @Published private(set) var status: Status = .idle

    private let preferences: PreferencesStore
    private var downloadSession: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var activeManifest: OfflineLexiconManifest?
    private var manifestTask: Task<Void, Never>?

    init(preferences: PreferencesStore = PreferencesStore()) {
        self.preferences = preferences
        super.init()
        refreshState()
    }

    var isBusy: Bool {
        switch status {
        case .fetchingManifest, .downloading, .extracting:
            return true
        case .idle, .failed:
            return false
        }
    }

    func refreshState() {
        let installed = OfflineLexiconPackLayout.isFullPackInstalled()
        isFullPackInstalled = installed
        installedBytes = installed ? OfflineLexiconPackLayout.fullPackTotalBytes() : 0
        activeTier = (installed && preferences.offlineLexiconTier == .full) ? .full : .lite
    }

    func selectTier(_ tier: OfflineLexiconTier) {
        if tier == .full && !isFullPackInstalled {
            startDownload()
            return
        }
        preferences.offlineLexiconTier = tier
        preferences.lexiconPackGeneration += 1
        refreshState()
    }

    func startDownload() {
        guard !isBusy else { return }
        guard hasSufficientDiskSpace() else {
            status = .failed("可用存储空间不足（需至少预留 120 MB）")
            return
        }
        status = .fetchingManifest
        manifestTask = Task { [weak self] in
            await self?.fetchManifestAndBeginDownload()
        }
    }

    func cancelDownload() {
        manifestTask?.cancel()
        manifestTask = nil
        downloadTask?.cancel()
        downloadTask = nil
        downloadSession?.invalidateAndCancel()
        downloadSession = nil
        activeManifest = nil
        status = .idle
    }

    func deleteFullPack() {
        cancelDownload()
        do {
            try OfflineLexiconPackLayout.removeFullPack()
            preferences.offlineLexiconTier = .lite
            preferences.lexiconPackGeneration += 1
            status = .idle
            refreshState()
        } catch {
            status = .failed("删除失败：\(error.localizedDescription)")
        }
    }

    private func manifestURL() -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "github.com"
        components.path = "/\(Self.releaseRepo)/releases/download/\(Self.releaseTag)/\(OfflineLexiconPackLayout.manifestFileName)"
        return components.url
    }

    private func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return Self.allowedHosts.contains(host)
    }

    private func hasSufficientDiskSpace() -> Bool {
        let url = ShuiShuiAppGroup.containerURL()
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let available = values.volumeAvailableCapacityForImportantUsage else {
            return true
        }
        return available >= Self.minimumFreeSpaceBytes
    }

    private func fetchManifestAndBeginDownload() async {
        guard let url = manifestURL() else {
            status = .failed("词库下载地址无效")
            return
        }
        do {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 60
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }

            let (data, response) = try await session.data(from: url)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else {
                status = .failed("无法连接词库服务器")
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                if http.statusCode == 404 {
                    status = .failed("尚未发布词库包（Release tag: \(Self.releaseTag)）")
                } else {
                    status = .failed("获取词库清单失败（HTTP \(http.statusCode)）")
                }
                return
            }
            let manifest = try JSONDecoder().decode(OfflineLexiconManifest.self, from: data)
            guard manifest.schemaVersion == 1,
                  let archiveURL = URL(string: manifest.archiveURL),
                  isAllowedDownloadURL(archiveURL) else {
                status = .failed("词库清单校验失败")
                return
            }

            activeManifest = manifest
            status = .downloading(progress: 0, writtenBytes: 0, totalBytes: manifest.archiveBytes)

            let dlConfig = URLSessionConfiguration.default
            dlConfig.waitsForConnectivity = true
            dlConfig.timeoutIntervalForRequest = 60
            dlConfig.timeoutIntervalForResource = 1800
            let dlSession = URLSession(configuration: dlConfig, delegate: self, delegateQueue: nil)
            downloadSession = dlSession
            let task = dlSession.downloadTask(with: archiveURL)
            downloadTask = task
            task.resume()
        } catch is CancellationError {
            status = .idle
        } catch {
            status = .failed("网络请求失败：\(error.localizedDescription)")
        }
    }

    private func handleDownloadedArchive(at tempArchiveURL: URL, manifest: OfflineLexiconManifest) {
        let fm = FileManager.default
        let stagingArchive = fm.temporaryDirectory.appendingPathComponent("sspack-\(UUID().uuidString).sspack")
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("sspack-out-\(UUID().uuidString)", isDirectory: true)

        do {
            try fm.moveItem(at: tempArchiveURL, to: stagingArchive)
        } catch {
            status = .failed("临时文件保存失败：\(error.localizedDescription)")
            return
        }

        status = .extracting(progress: 0)
        Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                try? FileManager.default.removeItem(at: stagingArchive)
                try? FileManager.default.removeItem(at: stagingDir)
            }
            do {
                let actualArchiveSHA = try OfflineLexiconArchiveExtractor.sha256Hex(of: stagingArchive)
                guard actualArchiveSHA.lowercased() == manifest.archiveSHA256.lowercased() else {
                    throw OfflineLexiconArchiveError.checksumMismatch(file: manifest.archiveFileName)
                }

                try OfflineLexiconArchiveExtractor.extract(
                    from: stagingArchive,
                    to: stagingDir
                ) { progress in
                    Task { @MainActor [weak self] in
                        self?.status = .extracting(progress: progress)
                    }
                }

                try OfflineLexiconPackLayout.installStagedFullPack(from: stagingDir)

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.preferences.offlineLexiconTier = .full
                    self.preferences.lexiconPackGeneration += 1
                    self.activeManifest = nil
                    self.downloadTask = nil
                    self.downloadSession?.finishTasksAndInvalidate()
                    self.downloadSession = nil
                    self.status = .idle
                    self.refreshState()
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.activeManifest = nil
                    self.downloadTask = nil
                    self.downloadSession?.invalidateAndCancel()
                    self.downloadSession = nil
                    self.status = .failed(error.localizedDescription)
                }
            }
        }
    }
}

extension OfflineLexiconPackManager: URLSessionDownloadDelegate, URLSessionTaskDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              Self.allowedHosts.contains(host) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let expected = totalBytesExpectedToWrite > 0
                ? totalBytesExpectedToWrite
                : (self.activeManifest?.archiveBytes ?? 1)
            let progress = min(1.0, max(0.0, Double(totalBytesWritten) / Double(max(1, expected))))
            self.status = .downloading(
                progress: progress,
                writtenBytes: totalBytesWritten,
                totalBytes: expected
            )
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Move out of URLSession's ephemeral temp location synchronously before returning.
        let preserved = FileManager.default.temporaryDirectory
            .appendingPathComponent("sspack-dl-\(UUID().uuidString).sspack")
        do {
            try FileManager.default.moveItem(at: location, to: preserved)
        } catch {
            Task { @MainActor [weak self] in
                self?.status = .failed("下载缓存读取失败：\(error.localizedDescription)")
            }
            return
        }

        Task { @MainActor [weak self] in
            guard let self, let manifest = self.activeManifest else {
                try? FileManager.default.removeItem(at: preserved)
                return
            }
            if let http = downloadTask.response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: preserved)
                self.status = .failed("下载词库失败（HTTP \(http.statusCode)）")
                return
            }
            self.handleDownloadedArchive(at: preserved, manifest: manifest)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let nsError = error as NSError
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.downloadTask = nil
            self.downloadSession?.invalidateAndCancel()
            self.downloadSession = nil
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                self.status = .idle
            } else {
                self.status = .failed("下载中断：\(error.localizedDescription)")
            }
        }
    }
}
