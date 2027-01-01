import Foundation
import UIKit
import Display
import TelegramCore
import AccountContext
import TelegramUIPreferences
import SettingsUI
import UndoUI
import ProfileModel

/// LuminaGram's rows, on a profile and in a bot page's menu: the number copied, the private note opened.
final class ProfileLuminaHandler: ProfileActionHandler {
    private let environment: ProfileActionEnvironment

    init(environment: ProfileActionEnvironment) {
        self.environment = environment
    }

    func perform(_ action: ProfileAction, source: ProfileActionSource) -> Bool {
        guard case let .lumina(action) = action else {
            return false
        }
        switch action {
        case let .copyId(id):
            UIPasteboard.general.string = id
            self.environment.toast(.copy(text: LuminaL10n.tr("ID copied")))
        case .openPrivateNote:
            if let peer = self.environment.userPeer {
                self.environment.push(luminaContactNoteController(context: self.environment.context, peerId: peer.id))
            }
        }
        return true
    }
}
