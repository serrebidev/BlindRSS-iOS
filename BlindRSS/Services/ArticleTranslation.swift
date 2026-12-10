// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Target-language choice for article translation (issue #13).
///
/// Translation itself stays with the services the app already uses:
/// Apple's on-device Translation framework when both languages are
/// downloaded (AppleIntelligence.translateOnDevice), otherwise the
/// keyless public Lingva/LibreTranslate backends in
/// TranslationService.swift. This type only owns the language list,
/// the stored choice, and how names are spoken. No new network
/// service is introduced.
enum TranslationTarget {
    /// Curated common targets the existing backends accept. The
    /// device language and any previously stored choice are always
    /// added to the picker on top of this list (see `options`), so a
    /// reader whose language is not listed here can still pick it.
    static let supportedCodes = [
        "ar", "cs", "da", "de", "el", "en", "es", "fa", "fi", "fr",
        "he", "hi", "hu", "id", "it", "ja", "ko", "nl", "no", "pl",
        "pt", "ro", "ru", "sv", "th", "tr", "uk", "vi", "zh-CN", "zh-TW",
    ]

    static let storageKey = "translation.targetLanguage"
    static let autoTranslateStorageKey = "translation.autoTranslate"

    /// Trims and cases a stored or typed code (" PT-br " -> "pt-BR"),
    /// or nil when it is not shaped like a language code at all.
    static func normalizedCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 12 else { return nil }
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        let language = parts[0].lowercased()
        guard (2...3).contains(language.count),
              language.allSatisfy({ $0.isLetter }) else { return nil }
        guard parts.count == 1 else {
            let region = parts[1].uppercased()
            guard (2...8).contains(region.count),
                  region.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
            return "\(language)-\(region)"
        }
        return language
    }

    /// Language part only ("zh-CN" -> "zh"), for same-language checks.
    static func baseCode(_ code: String) -> String {
        code.split(separator: "-").first.map(String.init)?.lowercased() ?? code.lowercased()
    }

    static func isSupported(_ raw: String?) -> Bool {
        guard let code = normalizedCode(raw) else { return false }
        return supportedCodes.contains { $0.lowercased() == code.lowercased() }
    }

    /// The device's own language when it is a supported target,
    /// otherwise English. This is the pre-#13 behaviour (translate
    /// into the device language), kept as the first-run default.
    static func defaultCode(deviceLanguageCode: String? = Locale.current.language.languageCode?.identifier) -> String {
        if let deviceLanguageCode, isSupported(deviceLanguageCode) {
            return normalizedCode(deviceLanguageCode) ?? "en"
        }
        return "en"
    }

    /// The code to actually translate into: the stored choice when
    /// it is usable, else the device default. A stored code outside
    /// the curated list is still honoured when its language part is
    /// listed (for example "es-ES" against "es"), and any other
    /// well-formed stored code is honoured too, because the public
    /// backends auto-detect and accept more codes than the picker
    /// lists; only a malformed value falls back.
    static func resolvedCode(stored: String?,
                              deviceLanguageCode: String? = Locale.current.language.languageCode?.identifier) -> String {
        if let stored = normalizedCode(stored) { return stored }
        return defaultCode(deviceLanguageCode: deviceLanguageCode)
    }

    /// Picker codes: the curated list plus the device language and
    /// the stored choice when they are not already there, sorted by
    /// their spoken names so the list reads in order by ear.
    static func options(stored: String? = nil,
                        deviceLanguageCode: String? = Locale.current.language.languageCode?.identifier,
                        in locale: Locale = .current) -> [String] {
        var codes = supportedCodes
        for candidate in [deviceLanguageCode, stored] {
            if let code = normalizedCode(candidate),
               !codes.contains(where: { $0.lowercased() == code.lowercased() }) {
                codes.append(code)
            }
        }
        return codes.sorted {
            localizedName(forCode: $0, in: locale).localizedStandardCompare(localizedName(forCode: $1, in: locale)) == .orderedAscending
        }
    }

    /// The language's name in the user's locale, for picker labels
    /// and spoken messages ("Spanish"), falling back to the code
    /// itself when the system has no name for it.
    static func localizedName(forCode code: String, in locale: Locale = .current) -> String {
        let identifier = code.replacingOccurrences(of: "-", with: "_")
        if let name = locale.localizedString(forIdentifier: identifier), !name.isEmpty {
            return name
        }
        if let name = locale.localizedString(forLanguageCode: baseCode(code)), !name.isEmpty {
            return name
        }
        return code
    }

    /// The article text's dominant language code, or nil when there
    /// is nothing to recognise. Used only to avoid translating an
    /// article that is already in the target language.
    static func detectLanguageCode(in text: String) -> String? {
        #if canImport(NaturalLanguage)
        let sample = String(text.prefix(2000))
        guard !sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let detected = recognizer.dominantLanguage?.rawValue else { return nil }
        return normalizedCode(detected)
        #else
        return nil
        #endif
    }

    static func isAlreadyInTarget(detectedCode: String?, target: String) -> Bool {
        guard let detectedCode else { return false }
        return baseCode(detectedCode) == baseCode(target)
    }

    static func isAlreadyInTarget(content: String, target: String) -> Bool {
        isAlreadyInTarget(detectedCode: detectLanguageCode(in: content), target: target)
    }
}

/// Whether the reader should start a translation now, pure and
/// unit-tested: the opt-in is on, a translation is not already
/// showing or in flight, there is text to translate, and the text is
/// not already in the target language.
enum ArticleTranslationDecision {
    static func shouldTranslate(autoTranslateEnabled: Bool, alreadyShowing: Bool,
                                alreadyTranslated: Bool, isTranslating: Bool,
                                hasContent: Bool, alreadyInTarget: Bool) -> Bool {
        autoTranslateEnabled && !alreadyShowing && !alreadyTranslated && !isTranslating
            && hasContent && !alreadyInTarget
    }

    /// The blocks to display: the translation only when one is
    /// showing and it produced text, otherwise always the original,
    /// so a failed or missing translation can never blank the reader.
    static func displayTexts(original: [String], translated: [String]?, showTranslation: Bool) -> [String] {
        if showTranslation, let translated, !translated.isEmpty { return translated }
        return original
    }

    static func failureMessage(targetName: String) -> String {
        "Translation into \(targetName) failed. Showing the original article."
    }

    static func successMessage(targetName: String) -> String {
        "Showing the translation into \(targetName)."
    }

    static func alreadyInTargetMessage(targetName: String) -> String {
        "This article is already in \(targetName). Showing the original."
    }
}

/// Bounded on-device cache of finished translations (issue #13):
/// unchanged content is never translated again for the same target.
/// Keyed by the SHA-256 of the article text plus the target code, so
/// edited content or a different target is a miss. Stored as JSON in
/// UserDefaults (no SwiftData, no schema change); when the entry
/// count passes the cap the least recently used entry is evicted.
final class TranslationCache {
    static let shared = TranslationCache()
    static let storageKey = "translationCache.v1"
    static let defaultMaxEntries = 40

    private struct Persisted: Codable {
        /// Cache keys, least recently used first.
        var order: [String]
        var entries: [String: [String]]
    }

    private let defaults: UserDefaults
    private let maxEntries: Int
    private let lock = NSLock()
    private var order: [String] = []
    private var entries: [String: [String]] = [:]

    init(defaults: UserDefaults = .standard, maxEntries: Int = TranslationCache.defaultMaxEntries) {
        self.defaults = defaults
        self.maxEntries = max(1, maxEntries)
        if let data = defaults.data(forKey: Self.storageKey),
           let persisted = try? JSONDecoder().decode(Persisted.self, from: data) {
            order = persisted.order.filter { persisted.entries[$0] != nil }
            entries = persisted.entries
            trimLocked()
        }
    }

    /// Hex SHA-256 of the content, so keys stay short and never carry
    /// article text into UserDefaults key names or logs.
    static func contentHash(_ content: String) -> String {
        SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func cacheKey(content: String, target: String) -> String {
        "\(contentHash(content)):\(target.lowercased())"
    }

    var entryCount: Int {
        lock.lock(); defer { lock.unlock() }
        return entries.count
    }

    func translatedBlocks(forContent content: String, target: String) -> [String]? {
        let key = Self.cacheKey(content: content, target: target)
        lock.lock(); defer { lock.unlock() }
        guard let hit = entries[key] else { return nil }
        touchLocked(key)
        saveLocked()
        return hit
    }

    func store(translated: [String], forContent content: String, target: String) {
        guard !translated.isEmpty else { return }
        let key = Self.cacheKey(content: content, target: target)
        lock.lock(); defer { lock.unlock() }
        entries[key] = translated
        if order.contains(key) { order.removeAll { $0 == key } }
        order.append(key)
        trimLocked()
        saveLocked()
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        order = []
        entries = [:]
        saveLocked()
    }

    private func touchLocked(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func trimLocked() {
        while entries.count > maxEntries, let oldest = order.first {
            order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
        order = order.filter { entries[$0] != nil }
    }

    private func saveLocked() {
        let persisted = Persisted(order: order, entries: entries)
        if let data = try? JSONEncoder().encode(persisted) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
