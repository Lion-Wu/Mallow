//
//  AppLocalization.swift
//  Mallow
//
//  Created by Lion Wu on 2023/12/25.
//

import Foundation

enum AppLocalization {
    static func chatTitle(_ storedTitle: String) -> String {
        storedTitle.isEmpty ? String(localized: "CHAT_TITLE_NEW", defaultValue: "New Chat") : storedTitle
    }
}
