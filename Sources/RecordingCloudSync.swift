import Foundation
import Combine

/// iCloud Drive-backed storage for recordings. Local Documents remains the fallback
/// when the app is unsigned, iCloud is unavailable, or the container is not provisioned.
final class RecordingCloudSync: ObservableObject {
    static let shared = RecordingCloudSync()

    @Published private(set) var isAvailable = false
    @Published private(set) var status = "Проверка iCloud…"
    @Published private(set) var lastSync: Date?

    private let containerIdentifier = "iCloud.com.example.demo"
    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []

    private init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(accountChanged),
            name: .NSUbiquityIdentityDidChange, object: nil
        )
        activate()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        query?.stop()
    }

    var cloudDocumentsURL: URL? {
        guard FileManager.default.ubiquityIdentityToken != nil,
              let root = FileManager.default.url(
                forUbiquityContainerIdentifier: containerIdentifier
              ) else { return nil }
        return root.appendingPathComponent("Documents", isDirectory: true)
    }

    func activate() {
        guard let cloudURL = cloudDocumentsURL else {
            isAvailable = false
            status = "iCloud недоступен — записи сохраняются на устройстве"
            return
        }

        do {
            try FileManager.default.createDirectory(
                at: cloudURL, withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: cloudURL.appendingPathComponent(".metadata", isDirectory: true),
                withIntermediateDirectories: true
            )
            Store.migrateLocalRecords(to: cloudURL)
            isAvailable = true
            status = "iCloud Drive подключён"
            startMetadataQuery()
        } catch {
            isAvailable = false
            status = "Ошибка iCloud: \(error.localizedDescription)"
        }
    }

    func refresh() {
        activate()
        guard isAvailable else { return }
        lastSync = Date()
        status = "Синхронизация через iCloud Drive"
    }

    @objc private func accountChanged() {
        DispatchQueue.main.async { self.activate() }
    }

    private func startMetadataQuery() {
        guard query == nil else { return }
        let q = NSMetadataQuery()
        q.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        q.predicate = NSPredicate(value: true)
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main
        ) { [weak self] _ in self?.processCloudItems(q) })
        observers.append(center.addObserver(
            forName: .NSMetadataQueryDidUpdate, object: q, queue: .main
        ) { [weak self] _ in self?.processCloudItems(q) })
        query = q
        q.start()
    }

    private func processCloudItems(_ q: NSMetadataQuery) {
        q.disableUpdates()
        defer { q.enableUpdates() }
        for case let item as NSMetadataItem in q.results ?? [] {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL else {
                continue
            }
            let downloading = item.value(forAttribute: NSMetadataUbiquitousItemIsDownloadedKey) as? Bool ?? true
            if !downloading {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
        }
        lastSync = Date()
        status = "iCloud Drive синхронизирует записи"
        NotificationCenter.default.post(name: .recordingCloudDidUpdate, object: nil)
    }
}

extension Notification.Name {
    static let recordingCloudDidUpdate = Notification.Name("recordingCloudDidUpdate")
}
