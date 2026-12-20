import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class TTSReadingPreferencesTests: XCTestCase {
    func testNewAndUnboundPreferencesDefaultToFalse() throws {
        let defaults = try isolatedDefaults()
        let preferences = TTSReadingPreferences(defaults: defaults, origin: "https://one.example.invalid")
        XCTAssertFalse(preferences.lookAhead)
        preferences.restore(token: UUID().uuidString)
        XCTAssertFalse(preferences.lookAhead)
        // 未登录时修改开关不应误写成某个账号的偏好；重建对象仍应默认关闭。
        preferences.lookAhead = true
        let fresh = TTSReadingPreferences(defaults: defaults, origin: "https://one.example.invalid")
        XCTAssertFalse(fresh.lookAhead)
        fresh.activate(username: "alice", token: UUID().uuidString)
        XCTAssertFalse(fresh.lookAhead)
    }

    func testAccountsKeepIndependentPreferences() throws {
        let defaults = try isolatedDefaults()
        let preferences = TTSReadingPreferences(defaults: defaults, origin: "https://one.example.invalid")
        preferences.activate(username: "alice", token: UUID().uuidString)
        preferences.lookAhead = true
        preferences.activate(username: "bob", token: UUID().uuidString)
        XCTAssertFalse(preferences.lookAhead)
        preferences.lookAhead = false
        preferences.activate(username: "alice", token: UUID().uuidString)
        XCTAssertTrue(preferences.lookAhead)
        preferences.activate(username: "bob", token: UUID().uuidString)
        XCTAssertFalse(preferences.lookAhead)
    }

    func testSameAccountRestoresAfterLoginChangesToken() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://one.example.invalid"
        let first = TTSReadingPreferences(defaults: defaults, origin: origin)
        first.activate(username: "alice", token: UUID().uuidString)
        first.lookAhead = true
        let newToken = UUID().uuidString
        let relogin = TTSReadingPreferences(defaults: defaults, origin: origin)
        relogin.activate(username: "alice", token: newToken)
        XCTAssertTrue(relogin.lookAhead, "账号偏好不能以每次都会变化的 token 作主键")
        let restarted = TTSReadingPreferences(defaults: defaults, origin: origin)
        restarted.restore(token: newToken)
        XCTAssertTrue(restarted.lookAhead)
    }

    func testBoundTokenRestoresPreferenceAfterObjectRecreation() throws {
        let defaults = try isolatedDefaults()
        let token = UUID().uuidString
        let preferences = TTSReadingPreferences(defaults: defaults, origin: "https://one.example.invalid")
        preferences.activate(username: "alice", token: token)
        preferences.lookAhead = true
        let restored = TTSReadingPreferences(defaults: defaults, origin: "https://one.example.invalid")
        restored.restore(token: token)
        XCTAssertTrue(restored.lookAhead)
        restored.lookAhead = false
        let again = TTSReadingPreferences(defaults: defaults, origin: "https://one.example.invalid")
        again.restore(token: token)
        XCTAssertFalse(again.lookAhead, "恢复身份后仍须把开关变更写回正确账号")
    }

    func testMismatchedTokenFallsBackAndCannotOverwritePreviousAccount() throws {
        let defaults = try isolatedDefaults()
        let token = UUID().uuidString
        let preferences = TTSReadingPreferences(defaults: defaults, origin: "https://one.example.invalid")
        preferences.activate(username: "alice", token: token)
        preferences.lookAhead = true
        preferences.restore(token: UUID().uuidString)
        XCTAssertFalse(preferences.lookAhead)
        // 失配后 accountKey 应清空；切换开关不能偷偷覆盖刚退出的账号。
        preferences.lookAhead = true
        preferences.lookAhead = false
        preferences.activate(username: "alice", token: token)
        XCTAssertTrue(preferences.lookAhead)
    }

    func testMalformedJSONAndStringFalseNeverEnableLookAhead() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://one.example.invalid"
        let token = UUID().uuidString
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: token)
        preferences.lookAhead = true
        let key = try storedKey(prefix: "english-learning:reading-preferences:", defaults: defaults)
        // JSON 的 Bool false、字符串 "false" 和损坏 JSON 是不同类型；损坏数据统一回退 false。
        let corruptValues: [Any] = [
            Data("not-json".utf8),
            Data(#"{"lookAhead":"false"}"#.utf8),
            Data(#"{"lookAhead":"true"}"#.utf8),
            Data(#"{"lookAhead":1}"#.utf8),
            Data(#"{"lookAhead":null}"#.utf8),
            Data("{}".utf8),
            "false"
        ]
        for value in corruptValues {
            defaults.set(value, forKey: key)
            let restored = TTSReadingPreferences(defaults: defaults, origin: origin)
            restored.restore(token: token)
            XCTAssertFalse(restored.lookAhead, "非 Bool 偏好值不能被当成 true")
        }
    }

    func testMalformedIdentityFallsBackWithoutDeletingAccountPreference() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://one.example.invalid"
        let token = UUID().uuidString
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: token)
        preferences.lookAhead = true
        let key = try storedKey(prefix: "english-learning:reading-identity:", defaults: defaults)
        defaults.set(Data("{broken".utf8), forKey: key)
        let restored = TTSReadingPreferences(defaults: defaults, origin: origin)
        restored.restore(token: token)
        XCTAssertFalse(restored.lookAhead)
        restored.activate(username: "alice", token: UUID().uuidString)
        XCTAssertTrue(restored.lookAhead)
    }

    func testLogoutClearsIdentityButKeepsAccountPreferenceForNextLogin() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://one.example.invalid"
        let token = UUID().uuidString
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: token)
        preferences.lookAhead = true
        preferences.reset()
        XCTAssertFalse(preferences.lookAhead)
        let restored = TTSReadingPreferences(defaults: defaults, origin: origin)
        restored.restore(token: token)
        XCTAssertFalse(restored.lookAhead, "退出已清除 token 与账号的本地映射")
        restored.activate(username: "alice", token: UUID().uuidString)
        XCTAssertTrue(restored.lookAhead, "重新成功登录相同账号应恢复原来的开关")
    }

    func testDifferentOriginsIsolatePreferenceAndTokenBinding() throws {
        let defaults = try isolatedDefaults()
        let token = UUID().uuidString
        let first = TTSReadingPreferences(defaults: defaults, origin: "https://one.example.invalid")
        first.activate(username: "alice", token: token)
        first.lookAhead = true
        let other = TTSReadingPreferences(defaults: defaults, origin: "https://two.example.invalid")
        other.restore(token: token)
        XCTAssertFalse(other.lookAhead, "相同 token 也不能恢复另一台服务器的身份")
        other.activate(username: "alice", token: token)
        XCTAssertFalse(other.lookAhead)
        other.lookAhead = false
        let restored = TTSReadingPreferences(defaults: defaults, origin: "https://one.example.invalid")
        restored.restore(token: token)
        XCTAssertTrue(restored.lookAhead)
        other.reset()
        restored.restore(token: token)
        XCTAssertTrue(restored.lookAhead, "退出另一 origin 不能清除当前 origin 的身份")
    }

    func testIdentityPointingOutsideCurrentOriginIsRejected() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://one.example.invalid"
        let token = UUID().uuidString
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: token)
        preferences.lookAhead = true
        let identityKey = try storedKey(prefix: "english-learning:reading-identity:", defaults: defaults)
        let identityData = try XCTUnwrap(defaults.data(forKey: identityKey))
        var identity = try XCTUnwrap(JSONSerialization.jsonObject(with: identityData) as? [String: String])
        // 保留正确 token 摘要，只把账号 key 换成另一命名空间，验证第二层 origin 校验。
        let foreignKey = "english-learning:reading-preferences:another-origin:alice"
        defaults.set(Data(#"{"lookAhead":true}"#.utf8), forKey: foreignKey)
        identity["accountKey"] = foreignKey
        defaults.set(try JSONSerialization.data(withJSONObject: identity), forKey: identityKey)
        let restored = TTSReadingPreferences(defaults: defaults, origin: origin)
        restored.restore(token: token)
        XCTAssertFalse(restored.lookAhead)
    }

    func testPronunciationAccentSharesAccountLifecycleAndPreservesLookAhead() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://dictionary.example.invalid"
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        XCTAssertEqual(preferences.pronunciationAccent, .us)
        preferences.activate(username: "alice", token: "alice-token")
        preferences.lookAhead = true
        preferences.pronunciationAccent = .uk
        preferences.activate(username: "bob", token: "bob-token")
        XCTAssertEqual(preferences.pronunciationAccent, .us)
        XCTAssertFalse(preferences.lookAhead)
        preferences.activate(username: "alice", token: "new-token")
        XCTAssertEqual(preferences.pronunciationAccent, .uk)
        XCTAssertTrue(preferences.lookAhead)
        let restarted = TTSReadingPreferences(defaults: defaults, origin: origin)
        restarted.restore(token: "new-token")
        XCTAssertEqual(restarted.pronunciationAccent, .uk)
        restarted.reset()
        XCTAssertEqual(restarted.pronunciationAccent, .us)
        restarted.activate(username: "alice", token: "third-token")
        XCTAssertEqual(restarted.pronunciationAccent, .uk, "退出后重新登录应保留账号口音")
    }

    func testOldPreferenceJSONAndUnknownAccentKeepExistingLookAhead() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://dictionary.example.invalid"
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: "token")
        preferences.lookAhead = true
        let key = try storedKey(prefix: "english-learning:reading-preferences:", defaults: defaults)
        // 旧版本没有口音字段；将来出现未知口音也不能导致现有 Bool 偏好丢失。
        for json in [#"{"lookAhead":true}"#, #"{"lookAhead":true,"pronunciationAccent":"future"}"#] {
            defaults.set(Data(json.utf8), forKey: key)
            let restored = TTSReadingPreferences(defaults: defaults, origin: origin)
            restored.restore(token: "token")
            XCTAssertTrue(restored.lookAhead)
            XCTAssertEqual(restored.pronunciationAccent, .us)
            restored.pronunciationAccent = .uk
            let again = TTSReadingPreferences(defaults: defaults, origin: origin)
            again.restore(token: "token")
            XCTAssertTrue(again.lookAhead)
            XCTAssertEqual(again.pronunciationAccent, .uk)
        }
    }

    func testAccentCannotLeakAcrossOriginsOrMismatchedTokens() throws {
        let defaults = try isolatedDefaults()
        let preferences = TTSReadingPreferences(defaults: defaults, origin: "https://one.example.invalid")
        preferences.activate(username: "alice", token: "token")
        preferences.pronunciationAccent = .uk
        preferences.restore(token: "mismatch")
        XCTAssertEqual(preferences.pronunciationAccent, .us)
        preferences.pronunciationAccent = .us
        preferences.activate(username: "alice", token: "token")
        XCTAssertEqual(preferences.pronunciationAccent, .uk)
        let other = TTSReadingPreferences(defaults: defaults, origin: "https://two.example.invalid")
        other.activate(username: "alice", token: "token")
        XCTAssertEqual(other.pronunciationAccent, .us)
    }

    func testLessonPreferencesPersistAcrossRestartLogoutAndAccountSwitch() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://reading.example.invalid"
        let first = TTSReadingPreferences(defaults: defaults, origin: origin)
        first.activate(username: "alice", token: "first-token")
        first.largeText = true
        first.showTranslation = false
        first.autoNext = false
        first.blindMode = true
        // 同时修改原有字段，确保保存新偏好不会丢掉前瞻与口音。
        first.lookAhead = true
        first.pronunciationAccent = .uk
        let restarted = TTSReadingPreferences(defaults: defaults, origin: origin)
        restarted.restore(token: "first-token")
        XCTAssertTrue(restarted.largeText)
        XCTAssertFalse(restarted.showTranslation)
        XCTAssertFalse(restarted.autoNext)
        XCTAssertTrue(restarted.blindMode)
        XCTAssertTrue(restarted.lookAhead)
        XCTAssertEqual(restarted.pronunciationAccent, .uk)
        restarted.reset()
        XCTAssertFalse(restarted.largeText)
        XCTAssertTrue(restarted.showTranslation)
        XCTAssertTrue(restarted.autoNext)
        XCTAssertFalse(restarted.blindMode)
        restarted.activate(username: "bob", token: "bob-token")
        XCTAssertFalse(restarted.largeText)
        XCTAssertTrue(restarted.showTranslation)
        XCTAssertTrue(restarted.autoNext)
        XCTAssertFalse(restarted.blindMode)
        restarted.activate(username: "alice", token: "new-token")
        XCTAssertTrue(restarted.largeText)
        XCTAssertFalse(restarted.showTranslation)
        XCTAssertFalse(restarted.autoNext)
        XCTAssertTrue(restarted.blindMode)
        // 关闭盲听只恢复图文可见性，不能悄悄打开用户原本关闭的译文。
        restarted.blindMode = false
        XCTAssertFalse(restarted.showTranslation)
        let other = TTSReadingPreferences(defaults: defaults, origin: "https://other.example.invalid")
        other.activate(username: "alice", token: "new-token")
        XCTAssertFalse(other.largeText)
        XCTAssertTrue(other.showTranslation)
        XCTAssertTrue(other.autoNext)
        XCTAssertFalse(other.blindMode)
    }

    func testOldAccountJSONMigratesReadingDefaultsWithoutLosingExistingFields() throws {
        let defaults = try isolatedDefaults()
        let preferences = TTSReadingPreferences(defaults: defaults, origin: "https://reading.example.invalid")
        preferences.activate(username: "alice", token: "token")
        preferences.lookAhead = true
        let key = try storedKey(prefix: "english-learning:reading-preferences:", defaults: defaults)
        defaults.set(Data(#"{"lookAhead":true,"pronunciationAccent":"uk"}"#.utf8), forKey: key)
        preferences.restore(token: "token")
        XCTAssertTrue(preferences.lookAhead)
        XCTAssertEqual(preferences.pronunciationAccent, .uk)
        XCTAssertFalse(preferences.largeText)
        XCTAssertTrue(preferences.showTranslation)
        XCTAssertTrue(preferences.autoNext)
        XCTAssertFalse(preferences.blindMode)
        preferences.showTranslation = false
        // 检查落盘字段，防止语言切换意外保存到另一份独立的偏好记录。
        let data = try XCTUnwrap(defaults.data(forKey: key))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["lessonLanguage"] as? String, "english")
        XCTAssertNil(json["showTranslation"], "不能与 Phase 2.2 的 lessonLanguage 保存为两套开关")
        XCTAssertEqual(json["lookAhead"] as? Bool, true)
        XCTAssertEqual(json["pronunciationAccent"] as? String, "uk")
    }

    func testTranslationToggleUsesPhase22LanguageKeyWithoutOverwritingItsOtherModes() throws {
        let defaults = try isolatedDefaults()
        let preferences = TTSReadingPreferences(defaults: defaults, origin: "https://reading.example.invalid")
        preferences.activate(username: "alice", token: "token")
        for language in LessonReadingLanguage.allCases {
            preferences.lessonLanguage = language
            let expected = language == .bilingual || language == .translation
            XCTAssertEqual(preferences.showTranslation, expected)
            preferences.showTranslation = expected
            XCTAssertEqual(preferences.lessonLanguage, language, "相同值不能破坏仅译文模式")
            preferences.largeText = true
            preferences.restore(token: "token")
            XCTAssertEqual(preferences.lessonLanguage, language, "修改其他偏好仍保留 2.2 的三档选择")
            preferences.showTranslation.toggle()
            XCTAssertEqual(preferences.lessonLanguage, expected ? .english : .bilingual)
        }
    }

    func testEveryLessonLanguagePersistsAlongsideExistingPreferences() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://lessons.example.invalid"
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        XCTAssertEqual(preferences.lessonLanguage, .bilingual)
        preferences.activate(username: "alice", token: "token")
        preferences.lookAhead = true
        preferences.pronunciationAccent = .uk
        // 三档逐一写入并重建对象，防止某一枚举值没有编码或恢复后覆盖已有字段。
        for language in LessonReadingLanguage.allCases {
            preferences.lessonLanguage = language
            let restarted = TTSReadingPreferences(defaults: defaults, origin: origin)
            restarted.restore(token: "token")
            XCTAssertEqual(restarted.lessonLanguage, language)
            XCTAssertTrue(restarted.lookAhead)
            XCTAssertEqual(restarted.pronunciationAccent, .uk)
            restarted.lookAhead = false
            restarted.pronunciationAccent = .us
            let changed = TTSReadingPreferences(defaults: defaults, origin: origin)
            changed.restore(token: "token")
            XCTAssertEqual(changed.lessonLanguage, language, "修改旧偏好不能丢失课文语言")
        }
    }

    func testLessonLanguageIsolatesAccountsOriginsAndUnboundTokens() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://lessons.example.invalid"
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: "alice-token")
        preferences.lessonLanguage = .english
        preferences.activate(username: "bob", token: "bob-token")
        XCTAssertEqual(preferences.lessonLanguage, .bilingual)
        preferences.lessonLanguage = .translation
        preferences.activate(username: "alice", token: "new-token")
        XCTAssertEqual(preferences.lessonLanguage, .english)
        preferences.reset()
        XCTAssertEqual(preferences.lessonLanguage, .bilingual)
        preferences.activate(username: "bob", token: "bob-token")
        XCTAssertEqual(preferences.lessonLanguage, .translation)
        preferences.restore(token: "mismatch")
        XCTAssertEqual(preferences.lessonLanguage, .bilingual)
        // 未绑定身份时写入不同档位，确认不会污染先前账号保存的仅英文偏好。
        preferences.lessonLanguage = .translation
        preferences.activate(username: "alice", token: "third-token")
        XCTAssertEqual(preferences.lessonLanguage, .english)
        let other = TTSReadingPreferences(defaults: defaults, origin: "https://other.example.invalid")
        other.activate(username: "alice", token: "third-token")
        XCTAssertEqual(other.lessonLanguage, .bilingual)
    }

    func testOldAndUnknownLessonLanguagePreserveLookAheadAndAccent() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://lessons.example.invalid"
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: "token")
        preferences.lessonLanguage = .english
        let key = try storedKey(prefix: "english-learning:reading-preferences:", defaults: defaults)
        // 缺失、null 和未来版本写入的新字符串都只回退语言，旧偏好值仍完整保留。
        for json in [
            #"{"lookAhead":true,"pronunciationAccent":"uk"}"#,
            #"{"lookAhead":true,"pronunciationAccent":"uk","lessonLanguage":null}"#,
            #"{"lookAhead":true,"pronunciationAccent":"uk","lessonLanguage":"future"}"#
        ] {
            defaults.set(Data(json.utf8), forKey: key)
            let restored = TTSReadingPreferences(defaults: defaults, origin: origin)
            restored.restore(token: "token")
            XCTAssertEqual(restored.lessonLanguage, .bilingual)
            XCTAssertTrue(restored.lookAhead)
            XCTAssertEqual(restored.pronunciationAccent, .uk)
            restored.lessonLanguage = .english
            let again = TTSReadingPreferences(defaults: defaults, origin: origin)
            again.restore(token: "token")
            XCTAssertEqual(again.lessonLanguage, .english)
            XCTAssertTrue(again.lookAhead)
            XCTAssertEqual(again.pronunciationAccent, .uk)
        }
    }

    func testLegacyHiddenLanguageRestoresAsEnglishAndWritesCanonicalValue() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://lessons.example.invalid"
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: "token")
        preferences.lessonLanguage = .translation
        let key = try storedKey(prefix: "english-learning:reading-preferences:", defaults: defaults)
        // 模拟早期分支保存的旧值；兼容读取不增加第四个枚举，也不改变已有口音和前瞻。
        defaults.set(Data(#"{"lookAhead":true,"pronunciationAccent":"uk","lessonLanguage":"hidden"}"#.utf8), forKey: key)
        let restored = TTSReadingPreferences(defaults: defaults, origin: origin)
        restored.restore(token: "token")
        XCTAssertEqual(restored.lessonLanguage, .english)
        XCTAssertTrue(restored.lookAhead)
        XCTAssertEqual(restored.pronunciationAccent, .uk)
        // 修改其他偏好也会把旧值规范为 english，后续重启不依赖旧分支的语义。
        restored.lookAhead = false
        let data = try XCTUnwrap(defaults.data(forKey: key))
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(stored["lessonLanguage"] as? String, "english")
        let again = TTSReadingPreferences(defaults: defaults, origin: origin)
        again.restore(token: "token")
        XCTAssertEqual(again.lessonLanguage, .english)
        XCTAssertFalse(again.lookAhead)
        XCTAssertEqual(again.pronunciationAccent, .uk)
    }

    func testComfortableRepeatAndSpeedPersistWithAccountAndOriginIsolation() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://p11-reading.example.invalid"
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        // 验证初始默认值符合原型约定：舒适排版关、单句循环关、倍速 1×。
        XCTAssertFalse(preferences.comfortableReading)
        XCTAssertFalse(preferences.repeatSentence)
        XCTAssertEqual(preferences.readingSpeed, 1)

        preferences.activate(username: "alice", token: "alice-token")
        preferences.comfortableReading = true
        preferences.repeatSentence = true
        preferences.readingSpeed = 1.5
        preferences.lookAhead = true
        preferences.pronunciationAccent = .uk
        preferences.lessonLanguage = .english

        // 切换账号后新账号必须看到独立默认值，不会串读 alice 的配置。
        preferences.activate(username: "bob", token: "bob-token")
        XCTAssertFalse(preferences.comfortableReading)
        XCTAssertFalse(preferences.repeatSentence)
        XCTAssertEqual(preferences.readingSpeed, 1)

        // 重启并切回 alice，所有新旧字段均完整恢复。
        let restarted = TTSReadingPreferences(defaults: defaults, origin: origin)
        restarted.activate(username: "alice", token: "alice-new-token")
        XCTAssertTrue(restarted.comfortableReading)
        XCTAssertTrue(restarted.repeatSentence)
        XCTAssertEqual(restarted.readingSpeed, 1.5)
        XCTAssertTrue(restarted.lookAhead)
        XCTAssertEqual(restarted.pronunciationAccent, .uk)
        XCTAssertEqual(restarted.lessonLanguage, .english)

        // 退出后内存态回到默认值，再次登录仍可恢复。
        restarted.reset()
        XCTAssertFalse(restarted.comfortableReading)
        XCTAssertFalse(restarted.repeatSentence)
        XCTAssertEqual(restarted.readingSpeed, 1)
        restarted.activate(username: "alice", token: "alice-third-token")
        XCTAssertTrue(restarted.comfortableReading)
        XCTAssertTrue(restarted.repeatSentence)
        XCTAssertEqual(restarted.readingSpeed, 1.5)

        // 不同 API origin 之间完全隔离。
        let otherOrigin = TTSReadingPreferences(defaults: defaults, origin: "https://other.example.invalid")
        otherOrigin.activate(username: "alice", token: "alice-third-token")
        XCTAssertFalse(otherOrigin.comfortableReading)
        XCTAssertFalse(otherOrigin.repeatSentence)
        XCTAssertEqual(otherOrigin.readingSpeed, 1)
    }

    func testReadingSpeedSupportsOnlyAllowedRatesAndMigratesLegacyJSON() throws {
        let defaults = try isolatedDefaults()
        let origin = "https://p11-speed.example.invalid"
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: "token")

        // 逐一验证原型与课文支持的 5 档倍速均可持久化并恢复。
        for speed in TTSReadingPreferences.supportedReadingSpeeds {
            preferences.readingSpeed = speed
            let restored = TTSReadingPreferences(defaults: defaults, origin: origin)
            restored.restore(token: "token")
            XCTAssertEqual(restored.readingSpeed, speed)
        }

        // 写入非法倍速时立即归一化回 1×，绝不向播放器透传非法值。
        for invalid in [Float(0), -1, 0.5, 3, .nan, .infinity] {
            preferences.readingSpeed = invalid
            XCTAssertEqual(preferences.readingSpeed, 1)
        }

        // 旧账号 JSON 缺失新字段，或存入未知倍速值时，安全回退默认且不丢失原有偏好。
        let key = try storedKey(prefix: "english-learning:reading-preferences:", defaults: defaults)
        for json in [
            #"{"lookAhead":true,"pronunciationAccent":"uk","largeText":true,"lessonLanguage":"translation","autoNext":false,"blindMode":true}"#,
            #"{"lookAhead":true,"pronunciationAccent":"uk","largeText":true,"lessonLanguage":"translation","autoNext":false,"blindMode":true,"readingSpeed":9.5}"#
        ] {
            defaults.set(Data(json.utf8), forKey: key)
            let restored = TTSReadingPreferences(defaults: defaults, origin: origin)
            restored.restore(token: "token")
            XCTAssertTrue(restored.lookAhead)
            XCTAssertEqual(restored.pronunciationAccent, .uk)
            XCTAssertTrue(restored.largeText)
            XCTAssertEqual(restored.lessonLanguage, .translation)
            XCTAssertFalse(restored.autoNext)
            XCTAssertTrue(restored.blindMode)
            XCTAssertFalse(restored.comfortableReading)
            XCTAssertFalse(restored.repeatSentence)
            XCTAssertEqual(restored.readingSpeed, 1)
        }
    }

    /// 每个测试只使用自己的随机 suite；结束后清除该 suite，不接触 standard 或真实账号配置。
    private func isolatedDefaults() throws -> UserDefaults {
        let name = "TTSReadingPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    /// 从本测试实际写入的数据找到 key，不在测试中重复实现 SHA256 等生产细节。
    private func storedKey(prefix: String, defaults: UserDefaults) throws -> String {
        let keys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
        XCTAssertEqual(keys.count, 1)
        return try XCTUnwrap(keys.first)
    }
}
