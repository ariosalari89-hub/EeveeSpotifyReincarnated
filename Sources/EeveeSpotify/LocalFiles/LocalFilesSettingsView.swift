import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Combine

typealias LocalFilesRouteOpener = (URL, @escaping (Bool) -> Void) -> Void

struct LocalFilesSettingsView: UIViewControllerRepresentable {
    var model: LocalFilesImportModel = .shared
    var openURL: LocalFilesRouteOpener = { url, completion in
        UIApplication.shared.open(url, options: [:], completionHandler: completion)
    }

    func makeUIViewController(context: Context) -> LocalFilesSettingsController {
        LocalFilesSettingsController(model: model, openURL: openURL)
    }

    func updateUIViewController(_ controller: LocalFilesSettingsController, context: Context) {}
}

final class LocalFilesSettingsController: UITableViewController, UIDocumentPickerDelegate {
    let model: LocalFilesImportModel
    private let openURL: LocalFilesRouteOpener
    private var state: LocalFilesImportModel.State
    private var observation: AnyCancellable?
    private weak var activePicker: UIDocumentPickerViewController?
    private var foregroundObservation: AnyCancellable?
    private var filesSection: Int { state.isImporting ? 2 : (state.results.isEmpty ? 1 : 3) }
    private let accent = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 30 / 255, green: 215 / 255, blue: 96 / 255, alpha: 1)
            : UIColor(red: 16 / 255, green: 112 / 255, blue: 49 / 255, alpha: 1)
    }
    private let secondaryText = UIColor { traits in
        UIColor(white: traits.userInterfaceStyle == .dark ? 0.72 : 0.35, alpha: 1)
    }

    init(model: LocalFilesImportModel, openURL: @escaping LocalFilesRouteOpener) {
        self.model = model
        self.openURL = openURL
        state = model.state
        super.init(style: .insetGrouped)
        title = "local_files_title".localized
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 72
        tableView.tintColor = accent
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(refreshFiles), for: .valueChanged)
        observation = model.$state.sink { [weak self] state in
            guard let self = self else { return }
            let announce = self.state.isRepairing && !state.isRepairing
            self.state = state
            self.tableView.reloadData()
            if announce { UIAccessibility.post(notification: .announcement, argument: state.repairMessage) }
            if !state.isLoadingFiles { self.refreshControl?.endRefreshing() }
        }
        foregroundObservation = NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in self?.model.refreshFiles() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.refreshFiles()
    }

    @objc private func refreshFiles() {
        model.refreshFiles()
        if !state.isBusy { model.index.schedule(.refresh) }
        if !model.state.isLoadingFiles { refreshControl?.endRefreshing() }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        filesSection + 1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == filesSection {
            return state.files.count + (state.filesError != nil || state.files.isEmpty ? 1 : 0)
        }
        if section == 0 { return 3 }
        return section == 1 && state.isImporting ? 2 : (section == 2 ? state.results.count : 1)
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0 ? "local_files_enable_note".localized : nil
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section == filesSection { return "local_files_imported".localized }
        return section == 2 ? "local_files_results".localized : nil
    }

    override func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = secondaryText
    }

    override func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = secondaryText
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == filesSection {
            if state.filesError != nil && indexPath.row == 0 {
                let cell = makeCell("local_files_load_failed".localized, detail: "local_files_retry".localized,
                                    identifier: "local_files_retry")
                cell.accessibilityTraits = .button
                cell.selectionStyle = .default
                return cell
            }
            if state.files.isEmpty {
                let key = state.isLoadingFiles ? "local_files_loading" : "local_files_empty"
                return makeCell(key.localized, identifier: key)
            }
            let file = state.files[indexPath.row - (state.filesError == nil ? 0 : 1)]
            let detail = state.changingFileID == file.id ? state.fileOperation?.localized
                : ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)
            let cell = makeCell(file.name, detail: detail,
                                identifier: "local_files_file")
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityTraits = state.isBusy ? [.button, .notEnabled] : .button
            cell.isUserInteractionEnabled = !state.isBusy
            cell.selectionStyle = .default
            return cell
        }
        if indexPath.section == 0 {
            let key = ["local_files_import", "local_files_open", "local_files_repair"][indexPath.row]
            let disabled = indexPath.row != 1 && state.isBusy
            let detail = state.isRepairing ? "local_files_repair_checking".localized :
                (state.repairMessage ?? "local_files_repair_hint".localized)
            let cell = makeCell(key.localized, detail: indexPath.row == 2 ? detail : nil, identifier: key)
            cell.textLabel?.textColor = disabled ? .secondaryLabel : accent
            cell.accessibilityTraits = disabled ? [.button, .notEnabled] : .button
            cell.isUserInteractionEnabled = !disabled
            cell.selectionStyle = .default
            let icons = ["square.and.arrow.down", "music.note.list", "arrow.triangle.2.circlepath"]
            cell.imageView?.image = UIImage(systemName: icons[indexPath.row])
            return cell
        }
        if indexPath.section == 1 {
            if state.isImporting {
                if indexPath.row == 1 {
                    let key = state.isStopping ? "local_files_stopping" : "local_files_stop"
                    let cell = makeCell(key.localized, identifier: "local_files_stop")
                    cell.textLabel?.textColor = state.isStopping ? .secondaryLabel : accent
                    cell.accessibilityTraits = state.isStopping ? [.button, .notEnabled] : .button
                    cell.isUserInteractionEnabled = !state.isStopping
                    cell.selectionStyle = .default
                    return cell
                }
                let title = String(format: "local_files_progress".localized,
                                   min(state.progress.completedFiles + 1, state.progress.totalFiles), state.progress.totalFiles)
                return makeCell(title, detail: state.progress.currentName, identifier: "local_files_progress")
            }
            let copied = state.results.filter { if case .copied = $0.outcome { return true }; return false }.count
            let present = state.results.filter { if case .alreadyPresent = $0.outcome { return true }; return false }.count
            let summary = String(format: "local_files_summary".localized, copied, present, state.results.count - copied - present)
            return makeCell("local_files_finished".localized, detail: summary, identifier: "local_files_summary")
        }
        let result = state.results[indexPath.row]
        return makeCell(result.sourceName, detail: status(for: result), identifier: "local_files_result")
    }

    private func makeCell(_ title: String, detail: String? = nil, identifier: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.text = title
        cell.textLabel?.font = .preferredFont(forTextStyle: .body)
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.text = detail
        cell.detailTextLabel?.font = .preferredFont(forTextStyle: .subheadline)
        cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
        cell.detailTextLabel?.numberOfLines = 0
        cell.detailTextLabel?.textColor = secondaryText
        cell.accessibilityIdentifier = identifier
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = title
        cell.accessibilityValue = detail
        cell.accessibilityTraits = .staticText
        cell.selectionStyle = .none
        return cell
    }

    private func status(for result: LocalAudioImportResult) -> String {
        switch result.outcome {
        case .copied(let url):
            return url.lastPathComponent == result.sourceName ? "local_files_copied".localized
                : String(format: "local_files_copied_as".localized, url.lastPathComponent)
        case .alreadyPresent: return "local_files_present".localized
        case .failed(let failure): return failure.rawValue.localized
        case .cancelled: return "local_files_cancelled".localized
        }
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == filesSection, !state.isBusy, presentedViewController == nil else { return nil }
        let index = indexPath.row - (state.filesError == nil ? 0 : 1)
        guard state.files.indices.contains(index) else { return nil }
        return swipeActions(for: state.files[index])
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == filesSection {
            guard !state.isBusy, presentedViewController == nil else { return }
            if state.filesError != nil && indexPath.row == 0 { model.refreshFiles(); return }
            let fileIndex = indexPath.row - (state.filesError == nil ? 0 : 1)
            guard state.files.indices.contains(fileIndex) else { return }
            showFileActions(state.files[fileIndex], from: tableView.cellForRow(at: indexPath) ?? tableView)
            return
        }
        if indexPath.section == 1 && indexPath.row == 1 && state.isImporting {
            model.stop()
            return
        }
        guard indexPath.section == 0, presentedViewController == nil else { return }
        if indexPath.row == 2 { model.repair(); return }
        if indexPath.row == 1 {
            guard let route = URL(string: "spotify:local-files") else { return }
            openURL(route) { [weak self] accepted in
                guard !accepted else { return }
                DispatchQueue.main.async {
                    guard let self = self, self.viewIfLoaded?.window != nil, self.presentedViewController == nil else { return }
                    let alert = UIAlertController(title: "local_files_open".localized,
                                                  message: "local_files_open_failed".localized, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "local_files_ok".localized, style: .default))
                    self.present(alert, animated: true)
                }
            }
            return
        }
        guard indexPath.row == 0, !state.isBusy else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.audio], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        activePicker = picker
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard controller === activePicker else { return }
        activePicker = nil
        controller.dismiss(animated: true)
        model.importSelection(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard controller === activePicker else { return }
        activePicker = nil
        controller.dismiss(animated: true)
    }
}
