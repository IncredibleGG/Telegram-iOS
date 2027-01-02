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

/// Two small files that go with every language: the identifier is the first thing a message needs, and no text is written
/// without the voice activity model.
private let luminaSpeechSharedModels = [LuminaSpeechManifest.languageIdentifier, LuminaSpeechManifest.voiceActivity]

/// What the store has and is downloading, whoever asked for it: this list, or a message in a chat.
struct LuminaSpeechModels {
    let downloaded: [LuminaSpeechModel]
    let sharedWithDictation: [LuminaSpeechModel]
    /// Those of the two small files that aren't here. Until they are, no language can be used.
    let missing: [LuminaSpeechModel]
    /// 0...1.
    let downloading: [LuminaSpeechModel: Double]

    /// The languages that work offline.
    var ready: [LuminaSpeechModel] {
        return self.missing.isEmpty ? self.downloaded + self.sharedWithDictation : []
    }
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
                missing: luminaSpeechSharedModels.filter { !store.isDownloaded($0) },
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
    private var progress: [LuminaSpeechModel: Double] = [:]
    private let progressPromise = ValuePromise<[LuminaSpeechModel: Double]>([:], ignoreRepeated: true)

    /// 0...1 of all that a language still needs, its own file or not. From the tap on, though the store may be busy and
    /// not begin at once.
    var started: Signal<[LuminaSpeechModel: Double], NoError> {
        return self.progressPromise.get()
    }

    func start(_ model: LuminaSpeechModel, failed: @escaping (LuminaSpeechDownloadError) -> Void) {
        guard self.requests[model] == nil else {
            return
        }
        self.setProgress(model, 0.0)
        self.requests[model] = LuminaSpeech.store.ensure([model] + luminaSpeechSharedModels, progress: { [weak self] progress in
            self?.setProgress(model, progress)
        }, completion: { [weak self] result in
            self?.requests[model] = nil
            self?.setProgress(model, nil)
            if case let .failure(error) = result, error != .deleted, error != .stopped {
                failed(error)
            }
        })
    }

    /// For a message that waits for it too: what the row shows is one download. What has arrived of it stays, for the
    /// next try.
    func cancel(_ model: LuminaSpeechModel) {
        self.requests.removeValue(forKey: model)?.cancel()
        self.setProgress(model, nil)
        LuminaSpeech.store.stop([model])
    }

    private func setProgress(_ model: LuminaSpeechModel, _ progress: Double?) {
        self.progress[model] = progress
        self.progressPromise.set(self.progress)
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
        /// `size`: of its own file, or of the small ones when only they are missing. `canBeDeleted`: its own is in our
        /// folder.
        case available(size: Int64, canBeDeleted: Bool)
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
            var longTapAction: (title: String, action: () -> Void)?
            switch row.state {
            case let .available(size, canBeDeleted):
                status = dataSizeString(size, formatting: DataSizeStringFormatting(strings: presentationData.strings, decimalSeparator: presentationData.dateTimeFormat.decimalSeparator))
                button = (LuminaL10n.tr("Download"), list.itemAccentColor)
                action = {
                    arguments.download(model)
                }
                if canBeDeleted {
                    longTapAction = (presentationData.strings.Common_Delete, {
                        arguments.delete(model, row.title)
                    })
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
            return ItemListDisclosureItem(presentationData: presentationData, title: row.title, attributedTitle: NSAttributedString(string: row.title, font: Font.regular(presentationData.fontSize.itemListBaseFontSize), textColor: list.itemPrimaryTextColor), label: detail.string, attributedLabel: detail, labelStyle: .multilineDetailText, sectionId: self.section, style: .blocks, disclosureStyle: .none, action: action, longTapAction: longTapAction)
        }
    }
}

private func luminaSpeechLanguagesControllerEntries(presentationData: PresentationData, models: LuminaSpeechModels, started: [LuminaSpeechModel: Double]) -> [LuminaSpeechLanguagesEntry] {
    let languageCode = presentationData.strings.baseLanguageCode
    let locale = Locale(identifier: languageCode)
    let separator = languageCode.hasPrefix("zh") || languageCode.hasPrefix("ja") ? "、" : ", "
    let precedes: (String, String) -> Bool = { lhs, rhs in
        return lhs.compare(rhs, options: [.caseInsensitive], range: nil, locale: locale) == .orderedAscending
    }
    let rows = LuminaSpeechManifest.recognizers.map { model -> LuminaSpeechLanguagesRow in
        let isDownloaded = models.downloaded.contains(model)
        let isHere = isDownloaded || models.sharedWithDictation.contains(model)
        let state: LuminaSpeechLanguagesRow.State
        if isDownloaded && models.missing.isEmpty {
            state = .downloaded
        } else if let value = started[model] ?? models.downloading[model] {
            state = .downloading(value)
        } else if isHere && models.missing.isEmpty {
            state = .sharedWithDictation
        } else {
            state = .available(size: isHere ? models.missing.reduce(0) { $0 + $1.gzSize } : model.gzSize, canBeDeleted: isDownloaded)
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
        LuminaSpeechDownloads.shared.started
    )
    |> map { presentationData, models, started -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(LuminaL10n.tr("Languages")), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: luminaSpeechLanguagesControllerEntries(presentationData: presentationData, models: models, started: started), style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    presentControllerImpl = { [weak controller] c, presentationContext in
        controller?.present(c, in: presentationContext)
    }
    return controller
}
