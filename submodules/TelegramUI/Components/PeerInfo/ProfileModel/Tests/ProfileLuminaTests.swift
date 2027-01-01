import XCTest
@testable import ProfileModel

/// LuminaGram's rows on a profile (the registration date, the number, the private note, when a chat was created), the
/// look-alike name warning, and what is left of them on a bot's widget page, which shows no rows: its ⋯ menu.
final class ProfileLuminaTests: XCTestCase {
    private func snapshot(phone: String? = nil, isBot: Bool = false, isUnofficialRisk: Bool = false, lumina: ProfileLuminaFacts) -> ProfileSnapshot {
        var s = ProfileSnapshot(title: "Name", statusText: "", level: nil, badge: nil, look: .standard, buttons: [.message, .mute(isMuted: false), .more], isContact: false, isSupport: false, isDeleted: false, isBot: isBot, isFake: false, isScam: false, isBlocked: false, phone: phone, usernames: ProfileUsernames(main: "name", additional: []), birthday: nil, about: nil, note: nil, headerHasMore: true, canReport: true, hasEncryptionKey: false, isUnofficialRisk: isUnofficialRisk, callEntries: [ProfileCallEntry(timestamp: 1, kind: .incoming, isVideo: false, isConference: false)])
        if isBot {
            s.bot = ProfileBotSnapshot()
        }
        s.lumina = lumina
        return s
    }

    private let rows: [ProfileLuminaRow] = [.registration("~May 2021"), .id("1234567"), .privateNote("")]
    private let context = ProfileRowContext(accountIsFromUS: false, birthdayGiftAllowed: true, canTranslateBio: false)

    func test_rows_followThePhone() {
        let user = profileContent(self.snapshot(phone: "+44 7000 000000", lumina: ProfileLuminaFacts(rows: self.rows)))
        XCTAssertEqual(user.infoRows, [.phone("+44 7000 000000", isAnonymous: false), .lumina(.registration("~May 2021")), .lumina(.id("1234567")), .lumina(.privateNote("")), .username(main: "name", additional: [])])
        // My Profile with the account's own number hidden: the screen takes the number out.
        let own = profileContent(self.snapshot(lumina: ProfileLuminaFacts(rows: [.hiddenPhone, .id("1234567")])))
        XCTAssertEqual(own.infoRows, [.lumina(.hiddenPhone), .lumina(.id("1234567")), .username(main: "name", additional: [])])
        // A bot has no phone.
        let bot = profileContent(self.snapshot(isBot: true, lumina: ProfileLuminaFacts(rows: self.rows)))
        XCTAssertEqual(bot.infoRows, [.lumina(.registration("~May 2021")), .lumina(.id("1234567")), .lumina(.privateNote("")), .username(main: "name", additional: [])])
    }

    func test_rows_leadInAGroupAndAChannel() {
        let lumina = ProfileLuminaFacts(rows: [.id("-1001234567"), .created("1 May 2021")])
        var group = self.snapshot(lumina: lumina)
        group.group = ProfileGroupSnapshot(isLegacy: false, hasCachedData: true, link: ProfileUsernames(main: "group", additional: []))
        XCTAssertEqual(profileContent(group).infoRows, [.lumina(.id("-1001234567")), .lumina(.created("1 May 2021")), .groupLink(main: "group", additional: [])])
        var channel = self.snapshot(lumina: lumina)
        channel.channel = ProfileChannelSnapshot(hasCachedData: true, link: ProfileUsernames(main: "channel", additional: []))
        XCTAssertEqual(profileContent(channel).infoRows, [.lumina(.id("-1001234567")), .lumina(.created("1 May 2021")), .groupLink(main: "channel", additional: [])])
    }

    func test_warning_followsTheUnofficialClients() {
        let risky = profileContent(self.snapshot(isUnofficialRisk: true, lumina: ProfileLuminaFacts(hasLookalikeName: true)))
        XCTAssertEqual(risky.leadingCards.prefix(2), [.unofficialWarning, .luminaLookalikeNameWarning])
        let named = profileContent(self.snapshot(lumina: ProfileLuminaFacts(hasLookalikeName: true)))
        XCTAssertEqual(named.leadingCards.first, .luminaLookalikeNameWarning)
        XCTAssertFalse(profileContent(self.snapshot(lumina: ProfileLuminaFacts())).leadingCards.contains(.luminaLookalikeNameWarning))
    }

    func test_taps() {
        XCTAssertEqual(profileRowInteraction(.lumina(.id("1234567")), context: self.context), ProfileRowInteraction(tap: .perform(.lumina(.copyId("1234567"))), menu: []))
        for note in ["", "Met in Lisbon"] {
            XCTAssertEqual(profileRowInteraction(.lumina(.privateNote(note)), context: self.context), ProfileRowInteraction(tap: .perform(.lumina(.openPrivateNote)), menu: []))
        }
        for row in [ProfileLuminaRow.hiddenPhone, .registration("~May 2021"), .created("1 May 2021")] {
            XCTAssertEqual(profileRowInteraction(.lumina(row), context: self.context), ProfileRowInteraction(tap: .none, menu: []))
        }
    }

    func test_aWidgetPagesMenuHasThem() {
        var more = ProfileMoreMenuInput(isSecretChat: false, isContact: false, isSupport: false, isDeleted: false, isBlocked: false, hasPhone: false, hasEncryptionKey: false, sendsPaidMessages: false, giftsDisallowed: false, walletAvailable: false, canTranslateChat: false, autoDeleteSeconds: nil, sharingDisabled: false, canReport: true)
        more.bot = ProfileBotMenuFacts(hasUsername: true, hasBotInfo: true, privacyPolicyUrl: nil, commands: [])
        func menu(buttons: [ProfileButtonKind], rows: [ProfileLuminaRow]) -> [ProfileMenuEntry] {
            return profileWidgetPageMenu(buttons: buttons, notification: ProfileNotificationState(isMuted: false, isSoundEnabled: true), moreMenu: more, buttonOpensApp: false, canAddToGroup: false, lumina: ProfileLuminaFacts(rows: rows))
        }
        let ours: [ProfileMenuEntry] = [
            .item(ProfileMenuItem(kind: .lumina(.registration("~May 2021")), action: nil)),
            .item(ProfileMenuItem(kind: .lumina(.id("1234567")), action: .lumina(.copyId("1234567")))),
            .item(ProfileMenuItem(kind: .lumina(.privateNote("")), action: .lumina(.openPrivateNote)))
        ]
        let plain = menu(buttons: [.mute(isMuted: false), .stop, .more], rows: [])
        let whole = menu(buttons: [.mute(isMuted: false), .stop, .more], rows: self.rows)
        // Between what the page hides of the header and the More menu, whose last items delete.
        XCTAssertEqual(whole, Array(plain[0 ..< 2]) + [.separator] + ours + Array(plain[2...]))
        XCTAssertEqual(plain[2], .separator)
        // Nothing hidden of the header: no separator leads.
        XCTAssertEqual(menu(buttons: [.more], rows: self.rows), ours + [.separator] + profileUserMoreMenu(more))
    }
}
