import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import TelegramUIPreferences
import ItemListUI
import PresentationDataUtils
import AccountContext
import UndoUI
import LuminaSpeechEngine

// LuminaGram: the languages of our own voice-to-text (TinyASR): which ones are on the device and how much space they
// take, to download one before a message needs it, and to delete one. Reached from "Voice & Media". The models are
// LuminaSpeechEngine's, from our own mirror; the official dictation has a folder of its own, which this never changes.

/// What went wrong with a download, and what to do about it. For the chat (`LuminaTranscriber`) too.
public func luminaSpeechDownloadErrorText(_ error: LuminaSpeechDownloadError) -> String {
    switch error {
    case .offline:
        return LuminaL10n.tr("The download didn't finish. Check your connection and try again.")
    case .server:
        return LuminaL10n.tr("The download server isn't answering. Try again later.")
    case .damaged:
        return LuminaL10n.tr("The download arrived damaged. Try again.")
    case .noSpace:
        return LuminaL10n.tr("There isn't enough free space on this device. Free up some space and try again.")
    case .disk, .deleted, .stopped:
        return LuminaL10n.tr("The download couldn't be saved on this device. Try again.")
    }
}

/// What the store has and is downloading, whoever asked for it: this list, or a message in a chat.
struct LuminaSpeechModels {
    let downloaded: [LuminaSpeechModel]
    let sharedWithDictation: [LuminaSpeechModel]
    /// 0...1.
    let downloading: [LuminaSpeechModel: Double]
}

/// At once, and after every change.
func luminaSpeechModels() -> Signal<LuminaSpeechModels, NoError> {
    return Signal { subscriber in
        let update: () -> Void = {
            let store = LuminaSpeech.store
            let downloaded = Set(store.downloaded)
            subscriber.putNext(LuminaSpeechModels(
                downloaded: LuminaSpeechManifest.recognizers.filter { downloaded.contains($0) },
                sharedWithDictation: LuminaSpeechManifest.recognizers.filter { !downloaded.contains($0) && store.isDownloaded($0) },
                downloading: store.downloads
            ))
        }
        update()
        let observers = [LuminaSpeechModelStore.didChange, LuminaSpeechModelStore.downloadsDidChange].map { name in
            return NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: { _ in
                update()
            })
        }
        return ActionDisposable {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
    |> runOn(Queue.mainQueue())
}

/// The downloads started in the list. They go on when it is closed. Main queue.
private final class LuminaSpeechDownloads {
    static let shared = LuminaSpeechDownloads()

    private var requests: [LuminaSpeechModel: LuminaSpeechModelStore.Request] = [:]
    private var starting = Set<LuminaSpeechModel>()
    private let startingPromise = ValuePromise<Set<LuminaSpeechModel>>([], ignoreRepeated: true)

    /// Those the store hasn't begun with, as it may be busy: the tap shows at once all the same.
    var startingModels: Signal<Set<LuminaSpeechModel>, NoError> {
        return self.startingPromise.get()
    }

    func start(_ model: LuminaSpeechModel, failed: @escaping (LuminaSpeechDownloadError) -> Void) {
        guard self.requests[model] == nil else {
            return
        }
        self.setStarting(model, true)
        // The voice activity model goes with every language, and the identifier is the first thing a message needs.
        self.requests[model] = LuminaSpeech.store.ensure([model, LuminaSpeechManifest.languageIdentifier, LuminaSpeechManifest.voiceActivity], progress: { [weak self] _ in
            self?.setStarting(model, false)
        }, completion: { [weak self] result in
            self?.requests[model] = nil
            self?.setStarting(model, false)
            if case let .failure(error) = result, error != .deleted, error != .stopped {
                failed(error)
            }
        })
    }

    /// For a message that waits for it too: what the row shows is one download. What has arrived of it stays, for the
    /// next try.
    func cancel(_ model: LuminaSpeechModel) {
        self.requests.removeValue(forKey: model)?.cancel()
        self.setStarting(model, false)
        LuminaSpeech.store.stop([model])
    }

    private func setStarting(_ model: LuminaSpeechModel, _ isStarting: Bool) {
        if isStarting {
            self.starting.insert(model)
        } else {
            self.starting.remove(model)
        }
        self.startingPromise.set(self.starting)
    }
}

private final class LuminaSpeechLanguagesControllerArguments {
    let download: (LuminaSpeechModel) -> Void
    let cancel: (LuminaSpeechModel) -> Void
    let delete: (LuminaSpeechModel, String) -> Void

    init(download: @escaping (LuminaSpeechModel) -> Void, cancel: @escaping (LuminaSpeechModel) -> Void, delete: @escaping (LuminaSpeechModel, String) -> Void) {
        self.download = download
        self.cancel = cancel
        self.delete = delete
    }
}

private enum LuminaSpeechLanguagesSection: Int32 {
    case downloaded
    case available
}

/// One model; some are for several languages.
private struct LuminaSpeechLanguagesRow: Equatable {
    enum State: Equatable {
        case available
        /// 0...1.
        case downloading(Double)
        case downloaded
        /// The official dictation downloaded it. It is used from there, and deleted there.
        case sharedWithDictation
    }

    let model: LuminaSpeechModel
    let title: String
    let state: State

    var isOnDevice: Bool {
        switch self.state {
        case .downloaded, .sharedWithDictation:
            return true
        case .available, .downloading:
            return false
        }
    }
}

private enum LuminaSpeechLanguagesEntry: ItemListNodeEntry {
    case downloadedHeader
    case downloadedNone
    case downloadedFooter
    case availableHeader
    /// `order`: its place in its section.
    case language(order: Int, row: LuminaSpeechLanguagesRow)

    var section: ItemListSectionId {
        switch self {
        case .downloadedHeader, .downloadedNone, .downloadedFooter:
            return LuminaSpeechLanguagesSection.downloaded.rawValue
        case .availableHeader:
            return LuminaSpeechLanguagesSection.available.rawValue
        case let .language(_, row):
            return (row.isOnDevice ? LuminaSpeechLanguagesSection.downloaded : LuminaSpeechLanguagesSection.available).rawValue
        }
    }

    var stableId: String {
        switch self {
        case .downloadedHeader:
            return "downloadedHeader"
        case .downloadedNone:
            return "downloadedNone"
        case .downloadedFooter:
            return "downloadedFooter"
        case .availableHeader:
            return "availableHeader"
        case let .language(_, row):
            return row.model.file
        }
    }

    private var position: Int {
        switch self {
        case .downloadedHeader:
            return 0
        case .downloadedNone:
            return 1
        case let .language(order, row):
            return (row.isOnDevice ? 2 : 2000) + order
        case .downloadedFooter:
            return 1000
        case .availableHeader:
            return 1001
        }
    }

    static func <(lhs: LuminaSpeechLanguagesEntry, rhs: LuminaSpeechLanguagesEntry) -> Bool {
        return lhs.position < rhs.position
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! LuminaSpeechLanguagesControllerArguments
        switch self {
        case .downloadedHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: LuminaL10n.tr("ON THIS DEVICE"), sectionId: self.section)
        case .downloadedNone:
            return ItemListDisclosureItem(presentationData: presentationData, title: LuminaL10n.tr("None yet"), enabled: false, label: "", sectionId: self.section, style: .blocks, disclosureStyle: .none, action: nil)
        case .downloadedFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain(LuminaL10n.tr("The first time a message needs a language, you're asked whether to download it. From then on it works offline. Your audio is never uploaded.")), sectionId: self.section)
        case .availableHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: LuminaL10n.tr("AVAILABLE TO DOWNLOAD"), sectionId: self.section)
        case let .language(_, row):
            let model = row.model
            let list = presentationData.theme.list
            let status: String
            let button: (title: String, color: UIColor)?
            let action: (() -> Void)?
            switch row.state {
            case .available:
                status = dataSizeString(model.gzSize, formatting: DataSizeStringFormatting(strings: presentationData.strings, decimalSeparator: presentationData.dateTimeFormat.decimalSeparator))
                button = (LuminaL10n.tr("Download"), list.itemAccentColor)
                action = {
                    arguments.download(model)
                }
            case let .downloading(progress):
                status = String(format: LuminaL10n.tr("Downloading… %@"), "\(Int(progress * 100.0))%")
                button = (presentationData.strings.Common_Cancel, list.itemAccentColor)
                action = {
                    arguments.cancel(model)
                }
            case .downloaded:
                status = dataSizeString(model.rawSize, formatting: DataSizeStringFormatting(strings: presentationData.strings, decimalSeparator: presentationData.dateTimeFormat.decimalSeparator))
                button = (presentationData.strings.Common_Delete, list.itemDestructiveColor)
                action = {
                    arguments.delete(model, row.title)
                }
            case .sharedWithDictation:
                status = LuminaL10n.tr("Downloaded for dictation")
                button = nil
                action = nil
            }
            // Under the names, which may take several lines: the size or the progress, and what a tap does.
            let detailFont = Font.regular(floor(presentationData.fontSize.itemListBaseFontSize * 15.0 / 17.0))
            let detail = NSMutableAttributedString(string: status, font: detailFont, textColor: list.itemSecondaryTextColor)
            if let button {
                detail.append(NSAttributedString(string: " · ", font: detailFont, textColor: list.itemSecondaryTextColor))
                detail.append(NSAttributedString(string: button.title, font: detailFont, textColor: button.color))
            }
            return ItemListDisclosureItem(presentationData: presentationData, title: row.title, attributedTitle: NSAttributedString(string: row.title, font: Font.regular(presentationData.fontSize.itemListBaseFontSize), textColor: list.itemPrimaryTextColor), label: detail.string, attributedLabel: detail, labelStyle: .multilineDetailText, sectionId: self.section, style: .blocks, disclosureStyle: .none, action: action)
        }
    }
}

private func luminaSpeechLanguagesControllerEntries(presentationData: PresentationData, models: LuminaSpeechModels, starting: Set<LuminaSpeechModel>) -> [LuminaSpeechLanguagesEntry] {
    let languageCode = presentationData.strings.baseLanguageCode
    let locale = Locale(identifier: languageCode)
    let separator = languageCode.hasPrefix("zh") || languageCode.hasPrefix("ja") ? "、" : ", "
    let precedes: (String, String) -> Bool = { lhs, rhs in
        return lhs.compare(rhs, options: [.caseInsensitive], range: nil, locale: locale) == .orderedAscending
    }
    let rows = LuminaSpeechManifest.recognizers.map { model -> LuminaSpeechLanguagesRow in
        let state: LuminaSpeechLanguagesRow.State
        if models.downloaded.contains(model) {
            state = .downloaded
        } else if let value = models.downloading[model] ?? (starting.contains(model) ? 0.0 : nil) {
            state = .downloading(value)
        } else if models.sharedWithDictation.contains(model) {
            state = .sharedWithDictation
        } else {
            state = .available
        }
        let names = LuminaSpeechManifest.heardLabels(of: model).map { LuminaSpeechManifest.name(ofHeard: $0, interfaceLanguage: languageCode) }
        return LuminaSpeechLanguagesRow(model: model, title: names.sorted(by: precedes).joined(separator: separator), state: state)
    }.sorted(by: { precedes($0.title, $1.title) })

    let onDevice = rows.filter(\.isOnDevice)
    var entries: [LuminaSpeechLanguagesEntry] = [.downloadedHeader]
    if onDevice.isEmpty {
        entries.append(.downloadedNone)
    }
    entries.append(contentsOf: onDevice.enumerated().map { .language(order: $0.offset, row: $0.element) })
    entries.append(.downloadedFooter)

    let available = rows.filter { !$0.isOnDevice }
    if !available.isEmpty {
        entries.append(.availableHeader)
        entries.append(contentsOf: available.enumerated().map { .language(order: $0.offset, row: $0.element) })
    }
    return entries
}

func luminaSpeechLanguagesController(context: AccountContext) -> ViewController {
    var presentControllerImpl: ((ViewController, PresentationContextType) -> Void)?

    func download(_ model: LuminaSpeechModel) {
        LuminaSpeechDownloads.shared.start(model, failed: { error in
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            presentControllerImpl?(UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: luminaSpeechDownloadErrorText(error), timeout: 6.0, customUndoText: LuminaL10n.tr("Try Again")), action: { action in
                if case .undo = action {
                    download(model)
                }
                return true
            }), .current)
        })
    }

    let arguments = LuminaSpeechLanguagesControllerArguments(download: { model in
        download(model)
    }, cancel: { model in
        LuminaSpeechDownloads.shared.cancel(model)
    }, delete: { model, title in
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        presentControllerImpl?(textAlertController(context: context, title: String(format: LuminaL10n.tr("Delete %@?"), title), text: LuminaL10n.tr("You can download it again at any time."), actions: [
            TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Cancel, action: {}),
            TextAlertAction(type: .destructiveAction, title: presentationData.strings.Common_Delete, action: {
                LuminaSpeech.store.delete([model])
            })
        ]), .window(.root))
    })

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        luminaSpeechModels(),
        LuminaSpeechDownloads.shared.startingModels
    )
    |> map { presentationData, models, starting -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(LuminaL10n.tr("Languages")), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: luminaSpeechLanguagesControllerEntries(presentationData: presentationData, models: models, starting: starting), style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    presentControllerImpl = { [weak controller] c, presentationContext in
        controller?.present(c, in: presentationContext)
    }
    return controller
}
