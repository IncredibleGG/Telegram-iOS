/// LuminaGram's rows on a profile, which today's screen has in `PeerInfoProfileItems.swift`. A bot whose profile is its
/// widget page opens on this screen and never on today's, so what one of them shows the other has to show too.
public enum ProfileLuminaRow: Equatable {
    /// The account's own number in My Profile, hidden by our switch: in place of the phone's row.
    case hiddenPhone
    /// When the account was registered: the date the server gives, or an estimate, which starts with "~".
    case registration(String)
    /// The peer's number; a tap copies it.
    case id(String)
    /// The private note, empty while there is none; a tap opens it.
    case privateNote(String)
    /// When the group or the channel was created.
    case created(String)

    var action: ProfileLuminaAction? {
        switch self {
        case let .id(id):
            return .copyId(id)
        case .privateNote:
            return .openPrivateNote
        case .hiddenPhone, .registration, .created:
            return nil
        }
    }
}

public enum ProfileLuminaAction: Equatable {
    case copyId(String)
    case openPrivateNote
}

/// What LuminaGram shows about a peer, resolved by the screen.
public struct ProfileLuminaFacts: Equatable {
    /// In the order they are shown, after the phone number.
    public var rows: [ProfileLuminaRow]
    /// The name mixes look-alike letters of different alphabets, as the names of those who pass for someone else do.
    public var hasLookalikeName: Bool

    public init(rows: [ProfileLuminaRow] = [], hasLookalikeName: Bool = false) {
        self.rows = rows
        self.hasLookalikeName = hasLookalikeName
    }

    var infoRows: [ProfileInfoRow] {
        return self.rows.map { .lumina($0) }
    }

    /// The rows as the items of a menu, where a bot's widget page hides them.
    var menuEntries: [ProfileMenuEntry] {
        return self.rows.map { row in
            return .item(ProfileMenuItem(kind: .lumina(row), action: row.action.map { .lumina($0) }))
        }
    }
}
