import Foundation
import Combine

public enum AppLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en

    public var id: String { rawValue }

    public var nativeDisplayName: String {
        switch self {
        case .system: return "Follow System / 跟随系统"
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        }
    }

    public var resolvedCode: String {
        switch self {
        case .zhHans: return "zh-Hans"
        case .zhHant: return "zh-Hant"
        case .en: return "en"
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            if preferred.hasPrefix("zh-Hant") || preferred.hasPrefix("zh-TW") || preferred.hasPrefix("zh-HK") || preferred.hasPrefix("zh-MO") {
                return "zh-Hant"
            }
            if preferred.hasPrefix("zh") {
                return "zh-Hans"
            }
            return "en"
        }
    }
}

public final class L10n: ObservableObject {
    public static let shared = L10n()

    @Published public var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: "slip.appLanguage")
            NotificationCenter.default.post(name: .slipLanguageDidChange, object: nil)
        }
    }

    private init() {
        let raw = UserDefaults.standard.string(forKey: "slip.appLanguage") ?? AppLanguage.system.rawValue
        self.language = AppLanguage(rawValue: raw) ?? .system
    }

    public static func t(_ key: String) -> String {
        shared.string(for: key)
    }

    public func string(for key: String) -> String {
        let code = language.resolvedCode
        if let entry = Self.table[key] {
            switch code {
            case "zh-Hans": return entry.zhHans
            case "zh-Hant": return entry.zhHant
            default: return entry.en
            }
        }
        return key
    }

    private struct Entry {
        let en: String
        let zhHans: String
        let zhHant: String
    }

    private static let table: [String: Entry] = [
        // General / Types
        "type.text": Entry(en: "Text", zhHans: "文本", zhHant: "文字"),
        "type.code": Entry(en: "Code", zhHans: "代码", zhHant: "程式碼"),
        "type.rtf": Entry(en: "Rich Text", zhHans: "富文本", zhHant: "富文字"),
        "type.link": Entry(en: "Link", zhHans: "链接", zhHant: "連結"),
        "type.image": Entry(en: "Image", zhHans: "图片", zhHant: "圖片"),
        "type.file": Entry(en: "File", zhHans: "文件", zhHant: "檔案"),
        "type.color": Entry(en: "Color", zhHans: "颜色", zhHant: "顏色"),
        "time.now": Entry(en: "now", zhHans: "刚刚", zhHant: "剛剛"),
        "unit.chars": Entry(en: "chars", zhHans: "字", zhHant: "字"),
        "unit.files": Entry(en: "files", zhHans: "个文件", zhHant: "個檔案"),
        "unit.one_file": Entry(en: "1 file", zhHans: "1 个文件", zhHant: "1 個檔案"),

        // Main Panel
        "panel.history": Entry(en: "Clipboard History", zhHans: "剪贴板历史", zhHant: "剪貼簿歷史"),
        "panel.search_placeholder": Entry(en: "Search clipboard...", zhHans: "搜索剪贴板...", zhHant: "搜尋剪貼簿..."),
        "panel.search_all_groups": Entry(en: "Searching all groups", zhHans: "跨全部分组搜索", zhHant: "跨全部分組搜尋"),
        "panel.search_current_group": Entry(en: "Search current group", zhHans: "仅搜索当前分组", zhHant: "僅搜尋目前分組"),
        "panel.filter_tooltip": Entry(en: "Filter by Type or App", zhHans: "按类型或来源应用筛选", zhHant: "按類型或來源應用篩選"),
        "panel.filter_type": Entry(en: "Content Type", zhHans: "内容类型", zhHant: "內容類型"),
        "panel.filter_all_types": Entry(en: "All Types", zhHans: "全部类型", zhHant: "全部類型"),
        "panel.filter_app": Entry(en: "Source App", zhHans: "来源应用", zhHant: "來源應用"),
        "panel.filter_all_apps": Entry(en: "All Apps", zhHans: "全部应用", zhHant: "全部應用"),
        "panel.empty": Entry(en: "No clipboard items yet", zhHans: "暂无剪贴板记录", zhHant: "暫無剪貼簿記錄"),
        "panel.no_match": Entry(en: "No matching items", zhHans: "没有匹配的记录", zhHant: "沒有符合的記錄"),
        "panel.items_count": Entry(en: "items", zhHans: "条记录", zhHant: "筆記錄"),
        "panel.selected_count": Entry(en: "selected", zhHans: "项已选", zhHant: "項已選"),
        "panel.shortcuts_hint": Entry(
            en: "↩ Paste  •  ⇧↩ Plain Text  •  Space Quick Look  •  ⌘R Rename  •  Esc Close",
            zhHans: "↩ 直接粘贴  •  ⇧↩ 纯文本  •  空格 预览  •  ⌘R 重命名  •  Esc 收起",
            zhHant: "↩ 直接貼上  •  ⇧↩ 純文字  •  空白鍵 預覽  •  ⌘R 重新命名  •  Esc 收起"
        ),
        "panel.accessibility_banner": Entry(
            en: "Grant Accessibility permission to enable Direct Paste into other apps.",
            zhHans: "授予「辅助功能」权限即可直接粘贴内容到其他应用。",
            zhHant: "授予「輔助使用」權限即可直接貼上內容到其他應用。"
        ),
        "panel.grant_access": Entry(en: "Grant Access", zhHans: "去授权", zhHant: "前往授權"),
        "panel.new_pinboard": Entry(en: "New Pinboard", zhHans: "新建分组", zhHant: "新增分組"),
        "panel.edit_pinboard": Entry(en: "Edit Pinboard", zhHans: "编辑分组", zhHant: "編輯分組"),
        "panel.delete_pinboard": Entry(en: "Delete Pinboard", zhHans: "删除分组", zhHant: "刪除分組"),
        "panel.pinboard_name": Entry(en: "Pinboard Name", zhHans: "分组名称", zhHant: "分組名稱"),
        "panel.pinboard_color": Entry(en: "Tag Color", zhHans: "标签颜色", zhHant: "標籤顏色"),
        "panel.rename_clip": Entry(en: "Rename Clip", zhHans: "重命名条目", zhHant: "重新命名項目"),
        "panel.custom_title": Entry(en: "Custom title", zhHans: "自定义标题", zhHant: "自訂標題"),
        "panel.edit_text": Entry(en: "Edit Text", zhHans: "编辑文本", zhHant: "編輯文字"),
        "panel.pin_window": Entry(en: "Keep Panel Open", zhHans: "固定面板", zhHant: "固定面板"),
        "panel.unpin_window": Entry(en: "Unpin Panel", zhHans: "取消固定", zhHant: "取消固定"),
        "panel.lan_share": Entry(en: "LAN QR Share & Transfer", zhHans: "局域网扫码快传", zhHant: "區網掃碼快傳"),
        "panel.preferences": Entry(en: "Preferences", zhHans: "偏好设置", zhHant: "偏好設定"),

        // Context Menu & Actions
        "action.paste": Entry(en: "Paste", zhHans: "粘贴", zhHant: "貼上"),
        "action.paste_plain": Entry(en: "Paste as Plain Text", zhHans: "粘贴为纯文本", zhHant: "貼上為純文字"),
        "action.quick_look": Entry(en: "Quick Look", zhHans: "快速预览", zhHant: "快速預覽"),
        "action.edit_text": Entry(en: "Edit Text...", zhHans: "编辑文本...", zhHant: "編輯文字..."),
        "action.rename": Entry(en: "Rename...", zhHans: "重命名...", zhHant: "重新命名..."),
        "action.pin_to": Entry(en: "Pin to Pinboard", zhHans: "收藏到分组", zhHant: "收藏到分組"),
        "action.add_stack": Entry(en: "Add to Paste Stack", zhHans: "加入顺序粘贴队列", zhHant: "加入順序貼上佇列"),
        "action.pin_note": Entry(en: "Pin as Sticky Note", zhHans: "固定为桌面便签", zhHant: "固定為桌面便條"),
        "action.share_lan": Entry(en: "Share via LAN QR...", zhHans: "局域网扫码分享...", zhHant: "區網掃碼分享..."),
        "action.delete_history": Entry(en: "Delete from History", zhHans: "从历史中删除", zhHant: "從歷史中刪除"),
        "action.remove_pinboard": Entry(en: "Remove from Pinboard", zhHans: "从分组中移除", zhHant: "從分組中移除"),
        "action.cancel": Entry(en: "Cancel", zhHans: "取消", zhHant: "取消"),
        "action.save": Entry(en: "Save", zhHans: "保存", zhHant: "儲存"),
        "action.create": Entry(en: "Create", zhHans: "创建", zhHant: "建立"),
        "action.close": Entry(en: "Close", zhHans: "关闭", zhHant: "關閉"),
        "action.clear": Entry(en: "Clear", zhHans: "清空", zhHant: "清空"),
        "action.copy": Entry(en: "Copy", zhHans: "复制", zhHant: "複製"),
        "action.copied": Entry(en: "Copied!", zhHans: "已复制!", zhHant: "已複製!"),
        "action.open_browser": Entry(en: "Open in Browser", zhHans: "在浏览器中打开", zhHant: "在瀏覽器中開啟"),
        "action.reveal_finder": Entry(en: "Reveal in Finder", zhHans: "在访达中显示", zhHant: "在 Finder 中顯示"),

        // Menu Bar
        "menu.show_panel": Entry(en: "Show Clipboard Panel", zhHans: "打开剪贴板面板", zhHant: "開啟剪貼簿面板"),
        "menu.open_stack": Entry(en: "Open Paste Stack", zhHans: "开启顺序粘贴队列", zhHant: "開啟順序貼上佇列"),
        "menu.hide_stack": Entry(en: "Hide Paste Stack", zhHans: "隐藏顺序粘贴队列", zhHant: "隱藏順序貼上佇列"),
        "menu.lan_transfer": Entry(en: "LAN Quick Transfer (QR)...", zhHans: "局域网扫码快传...", zhHant: "區網掃碼快傳..."),
        "menu.new_note": Entry(en: "New Sticky Note", zhHans: "新建桌面便签", zhHant: "新增桌面便條"),
        "menu.hide_notes": Entry(en: "Hide All Sticky Notes", zhHans: "一键隐藏全部便签", zhHant: "一鍵隱藏全部便條"),
        "menu.show_notes": Entry(en: "Show All Sticky Notes", zhHans: "恢复显示全部便签", zhHant: "恢復顯示全部便條"),
        "menu.manage_notes": Entry(en: "Manage All Sticky Notes...", zhHans: "管理所有便签...", zhHant: "管理所有便條..."),
        "menu.pause": Entry(en: "Pause Clipboard Recording", zhHans: "暂停剪贴板记录", zhHant: "暫停剪貼簿記錄"),
        "menu.resume": Entry(en: "Resume Clipboard Recording", zhHans: "恢复剪贴板记录", zhHant: "恢復剪貼簿記錄"),
        "menu.clear_history": Entry(en: "Clear Clipboard History", zhHans: "清空剪贴板历史", zhHant: "清空剪貼簿歷史"),
        "menu.preferences": Entry(en: "Preferences...", zhHans: "偏好设置...", zhHant: "偏好設定..."),
        "menu.quit": Entry(en: "Quit Slip", zhHans: "退出 Slip", zhHant: "結束 Slip"),

        // Preferences
        "prefs.title": Entry(en: "Slip Preferences", zhHans: "Slip 偏好设置", zhHant: "Slip 偏好設定"),
        "prefs.tab.general": Entry(en: "General", zhHans: "通用", zhHant: "一般"),
        "prefs.tab.shortcuts": Entry(en: "Shortcuts", zhHans: "快捷键", zhHant: "快捷鍵"),
        "prefs.tab.privacy": Entry(en: "Privacy", zhHans: "隐私与过滤", zhHant: "隱私與過濾"),
        "prefs.tab.lan": Entry(en: "LAN Share", zhHans: "局域网快传", zhHant: "區網快傳"),
        "prefs.tab.tailscale": Entry(en: "Device Sync", zhHans: "多设备同步", zhHant: "多裝置同步"),
        "prefs.tab.storage": Entry(en: "Storage", zhHans: "存储管理", zhHant: "儲存空間"),

        // Tailscale / LAN Multi-Device Sync
        "ts.section_service": Entry(en: "Multi-Device Sync (LAN & Tailscale)", zhHans: "多设备直连同步（局域网 / Tailscale 私网）", zhHant: "多裝置直連同步（區網 / Tailscale 私網）"),
        "ts.enable_listener": Entry(en: "Enable Multi-Device Sync Service", zhHans: "启用本机多设备同步服务", zhHant: "啟用本機多裝置同步服務"),
        "ts.status_label": Entry(en: "Network Status", zhHans: "监听状态", zhHant: "監聽狀態"),
        "ts.listen_port": Entry(en: "Listen Port", zhHans: "监听端口", zhHant: "監聽連接埠"),
        "ts.auto_push": Entry(en: "Auto-push new copies to all paired devices", zhHans: "自动推送新复制到所有已配对设备", zhHant: "自動推送新複製到所有已配對裝置"),
        "ts.section_discovered": Entry(en: "Nearby & Tailscale Devices", zhHans: "自动探测到的设备（局域网 / Tailscale）", zhHant: "自動偵測到的裝置（區網 / Tailscale）"),
        "ts.scan_now": Entry(en: "Scan Devices", zhHans: "重新扫描", zhHant: "重新掃描"),
        "ts.scanning": Entry(en: "Scanning...", zhHans: "扫描中...", zhHant: "掃描中..."),
        "ts.no_discovered": Entry(en: "No unpaired devices found yet. Ensure Slip sync is enabled on other Macs.", zhHans: "暂未发现未配对设备，请确保其他 Mac 已开启 Slip 同步服务。", zhHant: "暫未發現未配對裝置，請確保其他 Mac 已開啟 Slip 同步服務。"),
        "ts.pair_btn": Entry(en: "Pair", zhHans: "请求配对", zhHant: "請求配對"),
        "ts.pairing": Entry(en: "Waiting for approval...", zhHans: "等待对方确认...", zhHant: "等待對方確認..."),
        "ts.paired_badge": Entry(en: "Paired", zhHans: "已配对", zhHant: "已配對"),
        "ts.section_paired": Entry(en: "Paired Devices", zhHans: "已配对设备（支持多台）", zhHant: "已配對裝置（支援多台）"),
        "ts.no_paired": Entry(en: "No paired devices yet. Click 'Pair' on a discovered device above.", zhHans: "暂无已配对设备，请在上方发现列表中点击「请求配对」。", zhHant: "暫無已配對裝置，請在上方發現清單中點擊「請求配對」。"),
        "ts.pair_request_title": Entry(en: "Device Sync Pairing Request", zhHans: "收到设备同步配对请求", zhHant: "收到裝置同步配對請求"),
        "ts.pair_allow": Entry(en: "Allow & Pair", zhHans: "同意配对", zhHant: "同意配對"),
        "ts.pair_reject": Entry(en: "Decline", zhHans: "拒绝", zhHant: "拒絕"),
        "ts.pair_ok": Entry(en: "Paired successfully!", zhHans: "配对成功！", zhHant: "配對成功！"),
        "ts.pair_declined": Entry(en: "Pairing was declined by remote device.", zhHans: "对方拒绝了配对请求。", zhHant: "對方拒絕了配對請求。"),
        "ts.pull_all": Entry(en: "Pull from All Devices", zhHans: "从全部设备拉取", zhHant: "從全部裝置拉取"),
        "ts.manual_add": Entry(en: "Manual / Advanced Setup", zhHans: "手动添加设备（高级）", zhHant: "手動新增裝置（進階）"),
        "ts.add_device": Entry(en: "Add Device", zhHans: "添加设备", zhHant: "新增裝置"),
        "ts.remove": Entry(en: "Remove", zhHans: "移除", zhHant: "移除"),
        "ts.section_peer": Entry(en: "Peer Device & Bearer Auth Key", zhHans: "对端设备与 Bearer 鉴权密钥", zhHant: "對端裝置與 Bearer 鑑權金鑰"),
        "ts.peer_address": Entry(en: "Peer Address", zhHans: "对端地址", zhHant: "對端位址"),
        "ts.peer_placeholder": Entry(en: "100.x.y.z or *.ts.net", zhHans: "100.x.y.z 或 *.ts.net", zhHant: "100.x.y.z 或 *.ts.net"),
        "ts.local_key": Entry(en: "Local Key", zhHans: "本机密钥", zhHant: "本機金鑰"),
        "ts.import": Entry(en: "Import", zhHans: "导入", zhHant: "匯入"),
        "ts.reset": Entry(en: "Reset", zhHans: "重置", zhHant: "重設"),
        "ts.import_key_title": Entry(en: "Import Bearer Key", zhHans: "导入本机 Bearer 密钥", zhHant: "匯入本機 Bearer 金鑰"),
        "ts.import_key_placeholder": Entry(en: "Paste shared key (at least 16 chars)", zhHans: "粘贴共享密钥（至少 16 位）", zhHant: "貼上共享金鑰（至少 16 位）"),
        "ts.peer_key": Entry(en: "Peer Key (Optional)", zhHans: "对端密钥（可选）", zhHant: "對端金鑰（選填）"),
        "ts.peer_key_placeholder": Entry(en: "Leave empty to use Local Key", zhHans: "留空则默认使用本机密钥", zhHant: "留空則預設使用本機金鑰"),
        "ts.pull_now": Entry(en: "Pull Recent Clipboard from Peer Now", zhHans: "立即从对端拉取最近剪贴板", zhHant: "立即從對端拉取最近剪貼簿"),
        "ts.pulling": Entry(en: "Pulling...", zhHans: "正在拉取...", zhHant: "正在拉取..."),
        "ts.pull_ok": Entry(en: "Synced from peer", zhHans: "已从对端同步", zhHant: "已從對端同步"),
        "ts.err_invalid_peer": Entry(en: "Please enter a valid peer address (e.g. 100.x.y.z)", zhHans: "请输入有效的对端地址（如 100.x.y.z 或 *.ts.net）", zhHant: "請輸入有效的對端位址（如 100.x.y.z 或 *.ts.net）"),
        "ts.err_auth": Entry(en: "Bearer authentication failed (check keys)", zhHans: "Bearer 密钥校验失败，请检查两端密钥是否一致", zhHant: "Bearer 金鑰驗證失敗，請檢查兩端金鑰是否一致"),
        "prefs.language": Entry(en: "Language", zhHans: "界面语言", zhHant: "介面語言"),
        "prefs.launch_login": Entry(en: "Launch Slip at Login", zhHans: "开机自动启动", zhHant: "開機自動啟動"),
        "prefs.keep_history": Entry(en: "Keep History For", zhHans: "历史保留时长", zhHant: "歷史保留時長"),
        "prefs.plain_text": Entry(en: "Always paste as plain text", zhHans: "默认始终粘贴为纯文本", zhHant: "預設一律貼上為純文字"),
        "prefs.sound_effects": Entry(en: "Subtle tactile copy & paste sound", zhHans: "开启轻柔触感复制/粘贴音效", zhHant: "開啟輕柔觸感複製/貼上音效"),
        "prefs.preview_sound": Entry(en: "Preview", zhHans: "试听", zhHant: "試聽"),
        "prefs.fetch_links": Entry(en: "Auto-fetch link titles & previews", zhHans: "自动抓取链接标题与缩略图", zhHant: "自動擷取連結標題與縮圖"),
        "prefs.accessibility": Entry(en: "Accessibility Permission (Direct Paste)", zhHans: "辅助功能权限（直接粘贴）", zhHant: "輔助使用權限（直接貼上）"),
        "prefs.accessibility_ok": Entry(en: "Granted — Direct Paste & Paste Stack active.", zhHans: "已授权 — 直接粘贴与顺序粘贴已就绪。", zhHant: "已授權 — 直接貼上與順序貼上已就緒。"),
        "prefs.accessibility_missing": Entry(en: "Not granted — Slip copies to clipboard only.", zhHans: "未授权 — 当前仅写入系统剪贴板。", zhHant: "未授權 — 目前僅寫入系統剪貼簿。"),
        "prefs.refresh": Entry(en: "Refresh", zhHans: "刷新状态", zhHant: "重新整理"),
        "prefs.shortcuts_hint": Entry(
            en: "Click a shortcut button and press your desired key combination.",
            zhHans: "点击快捷键按钮后，按下想要设置的组合键（需包含 ⌘ / ⇧ / ⌥ / ⌃）。",
            zhHant: "點擊快捷鍵按鈕後，按下想要設定的組合鍵（需包含 ⌘ / ⇧ / ⌥ / ⌃）。"
        ),
        "prefs.press_keys": Entry(en: "Press keys...", zhHans: "请按下快捷键...", zhHant: "請按下快捷鍵..."),
        "prefs.reset_defaults": Entry(en: "Reset to Defaults", zhHans: "恢复默认快捷键", zhHant: "恢復預設快捷鍵"),
        "prefs.hide_capture": Entry(en: "Hide Main Panel & Paste Stack during screen sharing", zhHans: "录屏与共享屏幕时自动隐藏主面板和粘贴队列", zhHant: "錄影與共享螢幕時自動隱藏主面板與貼上佇列"),
        "prefs.hide_notes_capture": Entry(en: "Also hide Sticky Notes during screen sharing", zhHans: "录屏时同时隐藏桌面便签", zhHant: "錄影時同時隱藏桌面便條"),
        "prefs.ignored_apps": Entry(en: "Ignored Applications (Bundle IDs)", zhHans: "忽略应用列表（不记录复制内容）", zhHant: "忽略應用清單（不記錄複製內容）"),
        "prefs.add": Entry(en: "Add", zhHans: "添加", zhHant: "新增"),
        "prefs.lan_auto_copy": Entry(en: "Auto-copy received text to Mac clipboard", zhHans: "收到文本后自动写入 Mac 系统剪贴板", zhHant: "收到文字後自動寫入 Mac 系統剪貼簿"),
        "prefs.lan_allow_upload": Entry(en: "Allow bidirectional uploads by default", zhHans: "分享时默认允许对方反向发送内容", zhHant: "分享時預設允許對方反向傳送內容"),
        "prefs.lan_max_upload": Entry(en: "Max upload size", zhHans: "单次上传体积上限", zhHant: "單次上傳容量上限"),
        "prefs.lan_auto_close": Entry(en: "Auto-close server", zhHans: "服务自动关闭策略", zhHant: "服務自動關閉策略"),
        "prefs.blob_cache_size": Entry(en: "Local Blob Cache Size", zhHans: "本地图片与缓存占用", zhHant: "本機圖片與快取佔用"),
        "prefs.run_gc": Entry(en: "Clean Unused Cache", zhHans: "立即清理无用缓存", zhHant: "立即清理無用快取"),
        "prefs.clear_history": Entry(en: "Clear Clipboard History", zhHans: "清空剪贴板历史", zhHant: "清空剪貼簿歷史"),
        "prefs.gc_note": Entry(
            en: "Pinned items in Pinboards and Sticky Notes are never deleted when clearing history.",
            zhHans: "清空历史记录不会删除已收藏在 Pinboards 中的条目或桌面便签。",
            zhHant: "清空歷史記錄不會刪除已收藏在 Pinboards 中的項目或桌面便條。"
        ),

        // Retention & LAN policies
        "retention.oneDay": Entry(en: "1 Day", zhHans: "1 天", zhHant: "1 天"),
        "retention.oneWeek": Entry(en: "1 Week", zhHans: "1 周", zhHant: "1 週"),
        "retention.oneMonth": Entry(en: "1 Month", zhHans: "1 个月", zhHant: "1 個月"),
        "retention.oneYear": Entry(en: "1 Year", zhHans: "1 年", zhHant: "1 年"),
        "retention.forever": Entry(en: "Forever", zhHans: "永久保留", zhHant: "永久保留"),
        "lan.close.onWindowClose": Entry(en: "When window closes", zhHans: "关闭窗口即停止", zhHant: "關閉視窗即停止"),
        "lan.close.fiveMinutes": Entry(en: "5 minutes", zhHans: "5 分钟后自动关闭", zhHant: "5 分鐘後自動關閉"),
        "lan.close.fifteenMinutes": Entry(en: "15 minutes", zhHans: "15 分钟后自动关闭", zhHant: "15 分鐘後自動關閉"),
        "lan.close.thirtyMinutes": Entry(en: "30 minutes", zhHans: "30 分钟后自动关闭", zhHant: "30 分鐘後自動關閉"),

        // Hotkey Action Names
        "hotkey.toggleMainPanel": Entry(en: "Show / Hide Main Panel", zhHans: "呼出 / 隐藏主面板", zhHant: "呼出 / 隱藏主面板"),
        "hotkey.togglePasteStack": Entry(en: "Toggle Paste Stack", zhHans: "开启 / 关闭顺序粘贴队列", zhHant: "開啟 / 關閉順序貼上佇列"),
        "hotkey.pasteStackAll": Entry(en: "Paste All from Stack", zhHans: "一次性粘贴全部队列", zhHant: "一次性貼上全部佇列"),
        "hotkey.newStickyNote": Entry(en: "New Sticky Note", zhHans: "新建桌面便签", zhHant: "新增桌面便條"),
        "hotkey.toggleAllStickyNotes": Entry(en: "Show / Hide All Sticky Notes", zhHans: "一键显隐全部桌面便签", zhHant: "一鍵顯示/隱藏全部便條"),

        // Paste Stack
        "stack.title": Entry(en: "Paste Stack", zhHans: "顺序粘贴队列", zhHant: "順序貼上佇列"),
        "stack.empty": Entry(
            en: "Copy items with ⌘C to enqueue.\nPress ⌘V in any app to paste in order.",
            zhHans: "在任意应用中按 ⌘C 自动入栈。\n切到目标窗口连续按 ⌘V 逐条粘贴。",
            zhHant: "在任意應用中按 ⌘C 自動入佇列。\n切到目標視窗連續按 ⌘V 逐筆貼上。"
        ),
        "stack.reverse": Entry(en: "Reverse", zhHans: "反转队列", zhHant: "反轉佇列"),
        "stack.paste_all": Entry(en: "Paste All", zhHans: "一键全贴", zhHant: "一鍵全貼"),

        // LAN Share Window
        "lan.title": Entry(en: "LAN QR Share & Transfer", zhHans: "局域网扫码快传", zhHant: "區網掃碼快傳"),
        "lan.copy_link": Entry(en: "Copy LAN Link", zhHans: "复制局域网链接", zhHant: "複製區網連結"),
        "lan.stop_server": Entry(en: "Stop Server", zhHans: "停止服务", zhHant: "停止服務"),
        "lan.start_server": Entry(en: "Start Server", zhHans: "启动服务", zhHant: "啟動服務"),
        "lan.network_ip": Entry(en: "Network IP", zhHans: "本机局域网 IP", zhHant: "本機區網 IP"),
        "lan.allow_device_send": Entry(en: "Allow device to send to Mac", zhHans: "允许手机反向发送到 Mac", zhHant: "允許手機反向傳送到 Mac"),
        "lan.require_passcode": Entry(en: "Require 4-digit passcode", zhHans: "启用 4 位数字访问口令", zhHant: "啟用 4 位數字存取口令"),
        "lan.activity_log": Entry(en: "Activity Log", zhHans: "实时传输记录", zhHant: "即時傳輸記錄"),
        "lan.waiting": Entry(en: "Scan QR code with any phone on the same Wi-Fi...", zhHans: "同一 Wi-Fi 下手机扫码即可收发，无需安装 App...", zhHant: "同一 Wi-Fi 下手機掃碼即可收發，無需安裝 App..."),

        // Sticky Notes
        "notes.manager_title": Entry(en: "Sticky Notes Manager", zhHans: "桌面便签管理", zhHant: "桌面便條管理"),
        "notes.search": Entry(en: "Search sticky notes...", zhHans: "搜索便签...", zhHant: "搜尋便條..."),
        "notes.show_all": Entry(en: "Show All", zhHans: "显示全部", zhHant: "顯示全部"),
        "notes.hide_all": Entry(en: "Hide All", zhHans: "隐藏全部", zhHant: "隱藏全部"),
        "notes.new_note": Entry(en: "New Note", zhHans: "新建便签", zhHant: "新增便條"),
        "notes.archived": Entry(en: "Archived", zhHans: "已归档", zhHant: "已封存"),
        "notes.restore": Entry(en: "Restore", zhHans: "恢复", zhHant: "恢復"),
        "notes.archive": Entry(en: "Archive", zhHans: "归档", zhHant: "封存"),
        "notes.copy_md": Entry(en: "Copy Markdown", zhHans: "复制 Markdown 源码", zhHant: "複製 Markdown 原始碼"),
        "notes.export_md": Entry(en: "Export as Markdown...", zhHans: "导出为 Markdown...", zhHant: "匯出為 Markdown..."),
        "notes.collapse": Entry(en: "Collapse Note", zhHans: "折叠便签", zhHant: "摺疊便條"),
        "notes.expand": Entry(en: "Expand Note", zhHans: "展开便签", zhHant: "展開便條"),
        "notes.theme_color": Entry(en: "Theme Color", zhHans: "主题配色", zhHant: "主題配色"),
        "notes.all_spaces": Entry(en: "Visible on All Spaces", zhHans: "全桌面空间可见", zhHant: "全桌面空間可見"),
        "notes.opacity": Entry(en: "Opacity", zhHans: "透明度", zhHant: "透明度"),
        "notes.font": Entry(en: "Font", zhHans: "字号", zhHant: "字級"),

        // Tailscale Direct Sync (Real-time & Health)
        "ts.auto_write_pb": Entry(en: "Auto-write received clips to system clipboard", zhHans: "收到对端剪贴板后自动写入系统剪贴板", zhHant: "收到對端剪貼簿後自動寫入系統剪貼簿"),
        "ts.test_conn": Entry(en: "Test Connection", zhHans: "测试连接", zhHant: "測試連線"),
        "ts.testing": Entry(en: "Testing...", zhHans: "测试中...", zhHant: "測試中..."),
        "ts.conn_ok": Entry(en: "Connected", zhHans: "已连接", zhHant: "已連線"),
        "ts.copy_ip": Entry(en: "Copy IP", zhHans: "复制 IP", zhHant: "複製 IP"),
        "ts.synced_from_peer": Entry(en: "Synced latest clip from peer", zhHans: "已实时同步对端剪贴板", zhHant: "已即時同步對端剪貼簿"),

        // Additional QA Localization Keys
        "notes.editor_placeholder": Entry(
            en: "Type here... Supports # Heading, **bold**, - [ ] todo, ``` code...",
            zhHans: "输入内容，支持 # 标题、**加粗**、- [ ] 待办、``` 代码块...",
            zhHant: "輸入內容，支援 # 標題、**粗體**、- [ ] 待辦、``` 程式碼區塊..."
        ),
        "notes.pinned_on_top": Entry(en: "Pinned on Top", zhHans: "已置顶", zhHant: "已置頂"),
        "notes.pin_on_top": Entry(en: "Pin on Top", zhHans: "置顶便签", zhHant: "置頂便條"),
        "notes.fmt_heading": Entry(en: "Heading", zhHans: "标题", zhHant: "標題"),
        "notes.fmt_bold": Entry(en: "Bold (⌘B)", zhHans: "加粗 (⌘B)", zhHant: "粗體 (⌘B)"),
        "notes.fmt_italic": Entry(en: "Italic (⌘I)", zhHans: "斜体 (⌘I)", zhHant: "斜體 (⌘I)"),
        "notes.fmt_todo": Entry(en: "Task Checkbox", zhHans: "待办清单", zhHant: "待辦清單"),
        "notes.fmt_bullet": Entry(en: "Bullet List", zhHans: "无序列表", zhHant: "項目符號清單"),
        "notes.fmt_code": Entry(en: "Code Block", zhHans: "代码块", zhHant: "程式碼區塊"),
        "notes.empty": Entry(en: "No sticky notes yet", zhHans: "暂无桌面便签", zhHant: "暫無桌面便條"),
        "notes.delete": Entry(en: "Delete", zhHans: "永久删除", zhHant: "永久刪除"),
        "notes.delete_confirm_title": Entry(en: "Delete Sticky Note?", zhHans: "确认永久删除便签？", zhHant: "確認永久刪除便條？"),
        "notes.delete_confirm_msg": Entry(en: "This action cannot be undone.", zhHans: "删除后无法恢复。", zhHant: "刪除後無法復原。"),
        "notes.export_failed": Entry(en: "Failed to Export Note", zhHans: "导出便签失败", zhHant: "匯出便條失敗"),
        "lan.server_stopped": Entry(en: "Server stopped", zhHans: "服务已停止", zhHant: "服務已停止"),
        "menu.clear_confirm_title": Entry(en: "Clear Clipboard History?", zhHans: "确认清空剪贴板历史？", zhHant: "確認清空剪貼簿歷史？"),
        "menu.clear_confirm_msg": Entry(
            en: "All unpinned clipboard history will be removed. Pinned items and Sticky Notes will be kept.",
            zhHans: "所有未收藏的剪贴板历史将被清空，Pinboards 中的收藏和桌面便签不受影响。",
            zhHant: "所有未收藏的剪貼簿歷史將被清空，Pinboards 中的收藏與桌面便條不受影響。"
        ),
        "menu.paused_status": Entry(en: "Paused", zhHans: "已暂停", zhHant: "已暫停"),
        "menu.file": Entry(en: "File", zhHans: "文件", zhHant: "檔案"),
        "menu.edit": Entry(en: "Edit", zhHans: "编辑", zhHant: "編輯"),
        "menu.undo": Entry(en: "Undo", zhHans: "撤销", zhHant: "還原"),
        "menu.redo": Entry(en: "Redo", zhHans: "重做", zhHant: "重做"),
        "menu.cut": Entry(en: "Cut", zhHans: "剪切", zhHant: "剪下"),
        "menu.select_all": Entry(en: "Select All", zhHans: "全选", zhHant: "全選"),
        "menu.check_updates": Entry(en: "Check for Updates…", zhHans: "检查更新…", zhHant: "檢查更新…"),
        "action.ok": Entry(en: "OK", zhHans: "好", zhHant: "好"),

        // GitHub Release Updates
        "update.section": Entry(en: "Updates", zhHans: "软件更新", zhHant: "軟體更新"),
        "update.auto_check": Entry(en: "Automatically check for updates", zhHans: "自动检查更新", zhHant: "自動檢查更新"),
        "update.check_now": Entry(en: "Check Now", zhHans: "立即检查", zhHant: "立即檢查"),
        "update.checking": Entry(en: "Checking GitHub Releases…", zhHans: "正在检查 GitHub 发布版本…", zhHant: "正在檢查 GitHub 發佈版本…"),
        "update.current_version": Entry(en: "Current version", zhHans: "当前版本", zhHant: "目前版本"),
        "update.up_to_date_title": Entry(en: "You're Up to Date", zhHans: "已是最新版本", zhHant: "已是最新版本"),
        "update.up_to_date_msg": Entry(
            en: "Slip %@ is currently the newest version available.",
            zhHans: "Slip %@ 已是当前最新版本。",
            zhHant: "Slip %@ 已是目前最新版本。"
        ),
        "update.up_to_date_inline": Entry(en: "Up to date", zhHans: "已是最新", zhHant: "已是最新"),
        "update.available_title": Entry(en: "Slip %@ is Available", zhHans: "发现新版本 Slip %@", zhHant: "發現新版本 Slip %@"),
        "update.available_msg": Entry(
            en: "Version %@ is now available on GitHub (you have %@).",
            zhHans: "GitHub 已发布新版本 %@（当前版本 %@）。",
            zhHant: "GitHub 已發佈新版本 %@（目前版本 %@）。"
        ),
        "update.available_badge": Entry(en: "Update Available", zhHans: "有可用更新", zhHant: "有可用更新"),
        "update.install_relaunch": Entry(en: "Install & Relaunch", zhHans: "立即更新并重启", zhHant: "立即更新並重新啟動"),
        "update.downloading_title": Entry(en: "Downloading Slip %@…", zhHans: "正在下载 Slip %@…", zhHant: "正在下載 Slip %@…"),
        "update.downloading_pct": Entry(en: "Downloading update (%d%%)…", zhHans: "正在下载更新（%d%%）…", zhHant: "正在下載更新（%d%%）…"),
        "update.installing_title": Entry(en: "Installing Slip %@…", zhHans: "正在安装 Slip %@…", zhHant: "正在安裝 Slip %@…"),
        "update.installing_msg": Entry(en: "Verifying signature and preparing relaunch…", zhHans: "正在校验签名并准备重启应用…", zhHant: "正在驗證簽章並準備重新啟動應用…"),
        "update.download": Entry(en: "Download Update", zhHans: "下载更新", zhHant: "下載更新"),
        "update.view_release": Entry(en: "View on GitHub", zhHans: "查看更新说明", zhHant: "查看更新說明"),
        "update.open_releases": Entry(en: "Open GitHub Releases", zhHans: "前往 GitHub Releases", zhHant: "前往 GitHub Releases"),
        "update.skip_version": Entry(en: "Skip This Version", zhHans: "跳过此版本", zhHant: "略過此版本"),
        "update.later": Entry(en: "Later", zhHans: "稍后提醒", zhHant: "稍後提醒"),
        "update.failed_title": Entry(en: "Update Check Failed", zhHans: "检查更新失败", zhHant: "檢查更新失敗"),
        "update.err_invalid_repo": Entry(en: "Invalid GitHub repository configuration.", zhHans: "GitHub 仓库配置无效。", zhHant: "GitHub 儲存庫設定無效。"),
        "update.err_no_release": Entry(en: "No published releases found yet.", zhHans: "仓库暂未发布任何版本。", zhHant: "儲存庫暫未發佈任何版本。"),
        "update.err_http": Entry(en: "GitHub API returned an error", zhHans: "GitHub API 请求失败", zhHant: "GitHub API 請求失敗"),
        "update.err_invalid_payload": Entry(en: "Could not parse GitHub release information.", zhHans: "无法解析 GitHub 版本信息。", zhHant: "无法解析 GitHub 版本資訊。"),
        "update.err_download": Entry(en: "Failed to download update", zhHans: "下载更新失败", zhHant: "下載更新失敗"),
        "update.err_extract": Entry(en: "Failed to extract update archive.", zhHans: "解压更新包失败。", zhHant: "解壓縮更新套件失敗。"),
        "update.err_no_app": Entry(en: "No Slip.app bundle found inside update archive.", zhHans: "更新包中未找到 Slip.app。", zhHant: "更新套件中找不到 Slip.app。"),
        "update.err_signature": Entry(en: "Code signature verification failed for downloaded update.", zhHans: "更新包代码签名校验失败，已中止安装。", zhHant: "更新套件程式碼簽章驗證失敗，已中止安裝。"),
        "update.err_bundle_id": Entry(en: "Downloaded app bundle identifier does not match Slip.", zhHans: "更新包应用标识不匹配，已中止安装。", zhHant: "更新套件應用識別碼不相符，已中止安裝。"),
        "update.err_team_id": Entry(en: "Developer signature team mismatch; update aborted for security.", zhHans: "开发者签名团队不一致，出于安全已中止安装。", zhHant: "開發者簽章團隊不一致，出於安全已中止安裝。"),
        "update.err_install": Entry(en: "Could not launch update installer.", zhHans: "无法启动更新安装程序。", zhHant: "無法啟動更新安裝程式。")
    ]
}

public extension Notification.Name {
    static let slipLanguageDidChange = Notification.Name("com.slip.languageDidChange")
}
