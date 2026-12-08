import DisplayGuardCore
import Foundation

/// Every user-visible string in the app. Kept in code (not .lproj bundles) so a
/// language switch re-renders instantly; the exhaustive switch below makes a
/// missing translation a compile error.
enum L10nKey: CaseIterable {
    // Panel
    case statusPaused, statusNoDisplays, statusAllCompliant, statusIssues, statusUnconfigured, statusAsleep
    case guardHelpOn, guardHelpOff, calibrate, calibrateHelp
    case noDisplays, labelResolution, labelColor
    case resolutionUnreadable, colorUnreadable
    case healthCompliant, healthMismatch, healthAsleep
    case groupHiDPI, groupStandard, currentTag, showAllModes
    case retrainColorLink, retrainHelp
    case notGuarded, guardCurrent, unknownDisplay
    case recentLogs, noLogs, settings, logs, quit
    case configInvalid
    // Settings
    case settingsTitle, sectionGeneral, sectionDisplays, sectionFiles
    case language, languageSystem
    case autoGuard, autoGuardFooter
    case retryDelays, retryDelaysFooter, retryDelaysInvalid, apply, resetDefault
    case displaysEmpty, presenceOnline, presenceAsleep, presenceOffline
    case retrainOnConnect, restoreGamma, remove, removeHelp
    case configFile, logFile, openRawJSON, revealInFinder, openLogFile
    // Refresh rate and HiDPI override
    case refreshRate, cancel
    case hidpiOverride, hidpiActive, hidpiNotInstalled, hidpiUnavailable
    case hidpiEnable, hidpiAddCustom, hidpiAdd, hidpiDisable, hidpiPlaceholder, hidpiInvalid
    case hidpiDisableTitle, hidpiDisableMessage, hidpiReconnect
}

struct L10n {
    let language: ResolvedLanguage

    subscript(_ key: L10nKey) -> String {
        let t = Self.table(key)
        switch language {
        case .en: return t.en
        case .zhHans: return t.zh
        case .ja: return t.ja
        }
    }

    func format(_ key: L10nKey, _ args: CVarArg...) -> String {
        String(format: self[key], arguments: args)
    }

    /// Native names, shown untranslated in the language picker.
    static let languageNames: [(AppLanguage, String)] = [(.en, "English"), (.zhHans, "简体中文"), (.ja, "日本語")]

    static func table(_ key: L10nKey) -> (en: String, zh: String, ja: String) {
        switch key {
        case .statusPaused: return ("Paused", "已暂停", "一時停止中")
        case .statusNoDisplays: return ("No external displays", "无外接显示器", "外部ディスプレイなし")
        case .statusAllCompliant: return ("All on target", "全部合规", "すべて正常")
        case .statusIssues: return ("%d off target", "%d 台异常", "%d 台に異常")
        case .statusUnconfigured: return ("Not configured", "未配置", "未設定")
        case .statusAsleep: return ("Displays asleep", "显示器休眠中", "ディスプレイはスリープ中")
        case .guardHelpOn: return ("Guard is on. Click to pause.", "守护运行中，点击暂停", "監視中です。クリックで一時停止します。")
        case .guardHelpOff: return ("Guard is paused. Click to resume.", "守护已暂停，点击恢复", "一時停止中です。クリックで再開します。")
        case .calibrate: return ("Calibrate", "立即校准", "今すぐ補正")
        case .calibrateHelp: return ("Apply every target now and restore ColorSync gamma",
                                     "立即按配置校准所有外接显示器，并恢复 ColorSync Gamma",
                                     "すべての目標設定を今すぐ適用し、ColorSync ガンマを復元します")
        case .noDisplays: return ("No external displays detected", "未检测到外接显示器", "外部ディスプレイが検出されません")
        case .labelResolution: return ("Resolution", "分辨率", "解像度")
        case .labelColor: return ("Color", "色彩", "カラー")
        case .resolutionUnreadable: return ("Resolution unavailable", "无法读取分辨率", "解像度を取得できません")
        case .colorUnreadable: return ("Color mode unavailable", "无法读取色彩模式", "カラーモードを取得できません")
        case .healthCompliant: return ("Matches target", "与目标一致", "目標どおり")
        case .healthMismatch: return ("Differs from target", "与目标不一致", "目標と異なります")
        case .healthAsleep: return ("Asleep; calibrates on wake", "休眠中，唤醒后自动校准", "スリープ中。復帰時に補正します")
        case .groupHiDPI: return ("HiDPI", "HiDPI", "HiDPI")
        case .groupStandard: return ("Standard (1x)", "标准 (1x)", "標準 (1x)")
        case .currentTag: return ("current", "当前", "現在")
        case .showAllModes: return ("Show All Modes", "显示全部模式", "すべてのモードを表示")
        case .retrainColorLink: return ("Retrain Color Link", "色彩重握手", "カラーリンクを再ネゴシエート")
        case .retrainHelp: return ("Retrain Color Link: briefly switch the color encoding and back to renegotiate the HDMI link",
                                   "色彩重握手：临时切换色彩编码再切回，触发一次 HDMI 链路重握手",
                                   "カラーリンクの再ネゴシエート：カラーエンコーディングを一時的に切り替えて戻し、HDMI リンクを再確立します")
        case .notGuarded: return ("Not guarded", "未守护", "未監視")
        case .guardCurrent: return ("Guard Current", "守护当前状态", "現在の状態を監視")
        case .unknownDisplay: return ("External Display", "外接显示器", "外部ディスプレイ")
        case .recentLogs: return ("Recent Logs", "最近日志", "最近のログ")
        case .noLogs: return ("No log entries yet", "暂无日志", "ログはまだありません")
        case .settings: return ("Settings…", "设置…", "設定…")
        case .logs: return ("Logs", "日志", "ログ")
        case .quit: return ("Quit", "退出", "終了")
        case .configInvalid: return ("The config file is invalid; edits are disabled until it is fixed.",
                                     "配置文件无效，修正前不会写入任何更改。",
                                     "設定ファイルが無効です。修正されるまで変更は保存されません。")
        case .settingsTitle: return ("DisplayGuard Settings", "DisplayGuard 设置", "DisplayGuard 設定")
        case .sectionGeneral: return ("General", "通用", "一般")
        case .sectionDisplays: return ("Displays", "显示器", "ディスプレイ")
        case .sectionFiles: return ("Files & Advanced", "文件与高级", "ファイルと詳細設定")
        case .language: return ("Language", "语言", "言語")
        case .languageSystem: return ("System Default", "跟随系统", "システムのデフォルト")
        case .autoGuard: return ("Auto Guard", "自动守护", "自動監視")
        case .autoGuardFooter: return ("Reapplies targets after hotplug, wake and mode changes.",
                                       "在热插拔、唤醒和模式变化后自动恢复目标设置。",
                                       "接続、スリープ復帰、モード変更のあとに目標設定を再適用します。")
        case .retryDelays: return ("Retry Delays", "重试间隔", "再試行の間隔")
        case .retryDelaysFooter: return ("Seconds after an event, comma-separated (e.g. 1.5, 4.0, 8.0).",
                                         "事件发生后的重试秒数，用逗号分隔（如 1.5, 4.0, 8.0）。",
                                         "イベント後の秒数をカンマ区切りで指定します（例：1.5, 4.0, 8.0）。")
        case .retryDelaysInvalid: return ("Enter one or more numbers from 0 to 600, separated by commas.",
                                          "请输入一个或多个 0 到 600 之间的数字，用逗号分隔。",
                                          "0〜600 の数値を 1 つ以上、カンマ区切りで入力してください。")
        case .apply: return ("Apply", "应用", "適用")
        case .resetDefault: return ("Reset Default", "恢复默认", "デフォルトに戻す")
        case .displaysEmpty: return ("No displays are guarded yet. Use Guard Current in the menu bar panel.",
                                     "还没有守护任何显示器。可在菜单栏面板中点「守护当前状态」。",
                                     "監視中のディスプレイはありません。メニューバーのパネルで「現在の状態を監視」を選んでください。")
        case .presenceOnline: return ("Online", "在线", "オンライン")
        case .presenceAsleep: return ("Asleep", "休眠", "スリープ")
        case .presenceOffline: return ("Offline", "离线", "オフライン")
        case .retrainOnConnect: return ("Retrain on connect", "连接时重握手", "接続時に再ネゴシエート")
        case .restoreGamma: return ("Restore ColorSync gamma", "恢复 ColorSync Gamma", "ColorSync ガンマを復元")
        case .remove: return ("Remove", "移除", "削除")
        case .removeHelp: return ("Stop guarding this display", "不再守护此显示器", "このディスプレイの監視を停止します")
        case .configFile: return ("Config file", "配置文件", "設定ファイル")
        case .logFile: return ("Log file", "日志文件", "ログファイル")
        case .openRawJSON: return ("Open Raw JSON", "打开 JSON", "JSON を開く")
        case .revealInFinder: return ("Reveal in Finder", "在访达中显示", "Finder に表示")
        case .openLogFile: return ("Open Log File", "打开日志文件", "ログファイルを開く")
        case .refreshRate: return ("Refresh Rate", "刷新率", "リフレッシュレート")
        case .cancel: return ("Cancel", "取消", "キャンセル")
        case .hidpiOverride: return ("HiDPI Override", "HiDPI 覆盖", "HiDPI オーバーライド")
        case .hidpiActive: return ("Active (%d modes)", "已启用（%d 个档位）", "有効（%d モード）")
        case .hidpiNotInstalled: return ("Not installed", "未安装", "未インストール")
        case .hidpiUnavailable: return ("Unavailable for this display", "此显示器不支持", "このディスプレイでは使用できません")
        case .hidpiEnable: return ("Enable HiDPI", "启用 HiDPI", "HiDPI を有効にする")
        case .hidpiAddCustom: return ("Add Custom…", "添加自定义…", "カスタムを追加…")
        case .hidpiAdd: return ("Add", "添加", "追加")
        case .hidpiDisable: return ("Disable", "停用", "無効にする")
        case .hidpiPlaceholder: return ("e.g. 2240x1260", "如 2240x1260", "例：2240x1260")
        case .hidpiInvalid: return ("Enter an even size such as 2240x1260 (width 640–7680, height 480–4320).",
                                    "请输入偶数尺寸，如 2240x1260（宽 640–7680，高 480–4320）。",
                                    "2240x1260 のような偶数サイズを入力してください（幅 640〜7680、高さ 480〜4320）。")
        case .hidpiDisableTitle: return ("Remove the HiDPI override for all displays of this model?",
                                         "移除此型号所有显示器的 HiDPI 覆盖？",
                                         "このモデルのすべてのディスプレイの HiDPI オーバーライドを削除しますか？")
        case .hidpiDisableMessage: return ("This affects every display of the same model: after they reconnect, the extra HiDPI modes are gone. "
                                           + "Other models are not affected. The current file is backed up automatically to "
                                           + "~/Library/Application Support/DisplayGuard/override-backups, and you can enable HiDPI again at any time.",
                                           "此操作会影响同一型号的所有显示器：重新连接后，额外的 HiDPI 档位将消失，其他型号不受影响。"
                                           + "当前文件会自动备份到 ~/Library/Application Support/DisplayGuard/override-backups，之后也可以随时重新启用 HiDPI。",
                                           "同じモデルのすべてのディスプレイに影響します。再接続すると追加の HiDPI モードは使えなくなります。"
                                           + "ほかのモデルには影響しません。現在のファイルは ~/Library/Application Support/DisplayGuard/override-backups に"
                                           + "自動でバックアップされ、いつでも HiDPI を再度有効にできます。")
        case .hidpiReconnect: return ("Reconnecting the display or signing out is required for macOS to load updated HiDPI modes.",
                                      "需要重新连接显示器或注销，macOS 才会加载更新后的 HiDPI 档位。",
                                      "更新した HiDPI モードを macOS に読み込ませるには、ディスプレイの再接続またはログアウトが必要です。")
        }
    }
}

extension L10n {
    func status(_ status: PanelStatus) -> String {
        switch status {
        case .paused: return self[.statusPaused]
        case .noDisplays: return self[.statusNoDisplays]
        case .allCompliant: return self[.statusAllCompliant]
        case .issues(let n): return format(.statusIssues, n)
        case .unconfigured: return self[.statusUnconfigured]
        case .asleep: return self[.statusAsleep]
        }
    }

    /// "Color: 8-bit YCbCr 4:4:4 Limited → 8-bit RGB Full"
    func issue(_ issue: DeviationIssue) -> String {
        let separator = language == .en ? ": " : "："
        switch issue {
        case .resolution(let current, let target): return "\(self[.labelResolution])\(separator)\(current) → \(target)"
        case .color(let current, let target): return "\(self[.labelColor])\(separator)\(current) → \(target)"
        case .resolutionUnreadable: return self[.resolutionUnreadable]
        case .colorUnreadable: return self[.colorUnreadable]
        }
    }

    func group(_ kind: ModeGroupKind) -> String {
        kind == .hidpi ? self[.groupHiDPI] : self[.groupStandard]
    }

    func presence(_ presence: DisplayPresence) -> String {
        switch presence {
        case .online: return self[.presenceOnline]
        case .asleep: return self[.presenceAsleep]
        case .offline: return self[.presenceOffline]
        }
    }
}
