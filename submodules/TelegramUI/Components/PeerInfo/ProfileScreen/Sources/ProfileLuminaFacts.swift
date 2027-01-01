import Foundation
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import TelegramUIPreferences
import PeerInfoData
import ProfileModel

extension ProfileSnapshot {
    /// LuminaGram: our rows and our warning, as today's screen has them (`PeerInfoProfileItems.swift`), and the account's
    /// own number hidden by its switch.
    mutating func applyLumina(data: PeerInfoScreenData, presentationData: PresentationData) {
        self.lumina = ProfileLuminaFacts(data: data, isMyProfile: self.isMyProfile, presentationData: presentationData)
        if self.isMyProfile && self.phone != nil && LuminaSettingsCache.settings.hideOwnPhone {
            self.phone = nil
            self.lumina.rows.insert(.hiddenPhone, at: 0)
        }
    }
}

extension ProfileLuminaFacts {
    /// Everything here is known on the device already; nothing is asked of the server.
    init(data: PeerInfoScreenData, isMyProfile: Bool, presentationData: PresentationData) {
        let strings = presentationData.strings
        let created: (Int32?) -> [ProfileLuminaRow] = { timestamp in
            guard let timestamp, timestamp > 0 else {
                return []
            }
            return [.created(stringForMediumDate(timestamp: timestamp, strings: strings, dateTimeFormat: presentationData.dateTimeFormat, withTime: false))]
        }
        switch data.peer {
        case let .user(user):
            let settings = LuminaSettingsCache.settings
            let userId = user.id.toInt64()
            var rows: [ProfileLuminaRow] = []
            if !isMyProfile && settings.showRegistrationDate {
                if let date = (data.cachedData as? CachedUserData)?.peerStatusSettings?.registrationDate, !date.isEmpty {
                    rows.append(.registration(date))
                } else if let (month, year) = LuminaRegistrationDate.estimatedMonthAndYear(userId: userId) {
                    rows.append(.registration("~" + stringForMonth(strings: strings, month: month, ofYear: year)))
                }
            }
            rows.append(.id("\(user.id.id._internalGetInt64Value())"))
            if !isMyProfile {
                rows.append(.privateNote(settings.contactNotes.first(where: { $0.peerId == userId })?.note ?? ""))
            }
            let hasLookalikeName = !isMyProfile && settings.homoglyphWarn && LuminaHomoglyph.containsSuspiciousChars(EnginePeer.user(user).compactDisplayTitle)
            self.init(rows: rows, hasLookalikeName: hasLookalikeName)
        case let .channel(channel):
            // `channel.creationDate` is when the account joined, not this.
            self.init(rows: [.id("-100\(channel.id.id._internalGetInt64Value())")] + created(data.channelCreationTimestamp))
        case let .legacyGroup(group):
            self.init(rows: [.id("-\(group.id.id._internalGetInt64Value())")] + created(group.creationDate))
        default:
            self.init()
        }
    }

    static var lookalikeNameWarning: String {
        return LuminaL10n.tr("This name mixes look-alike characters from different alphabets — a common trick used to impersonate someone. Verify who you're talking to before trusting this contact.")
    }
}

extension ProfileLuminaRow {
    func label(strings: PresentationStrings) -> String {
        switch self {
        case .hiddenPhone:
            return strings.ContactInfo_PhoneLabelMobile
        case .registration:
            return LuminaL10n.tr("Registration")
        case .id:
            return "ID"
        case .privateNote:
            return LuminaL10n.tr("Note")
        case .created:
            return LuminaL10n.tr("Created")
        }
    }

    var value: String {
        switch self {
        case .hiddenPhone:
            return LuminaHidePhone.maskedText
        case let .registration(text), let .id(text), let .created(text):
            return text
        case let .privateNote(note):
            return note.isEmpty ? LuminaL10n.tr("Add a private note") : note
        }
    }

    /// The value itself is what a tap does something with: the number to copy, the note to add.
    var isAccented: Bool {
        switch self {
        case .id:
            return true
        case let .privateNote(note):
            return note.isEmpty
        case .hiddenPhone, .registration, .created:
            return false
        }
    }
}
