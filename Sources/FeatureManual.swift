// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

private enum ManualTopic: String, CaseIterable, Identifiable {
    case scan, comparison, dates, browser, duplicates, playback, windows, vision
    var id: Self { self }

    var heading: String {
        switch self {
        case .scan: return "scan"
        case .comparison: return "compare"
        case .dates: return "capture_date"
        case .browser: return "files"
        case .playback: return "video"
        case .windows: return "preview_window_size"
        case .duplicates: return "dupe_title"
        case .vision: return "local_vision"
        }
    }
    var icon: String {
        switch self {
        case .scan: return "externaldrive"
        case .comparison: return "square.on.square"
        case .dates: return "calendar"
        case .browser: return "photo.on.rectangle"
        case .playback: return "film"
        case .windows: return "macwindow.on.rectangle"
        case .duplicates: return "square.on.square"
        case .vision: return "tag"
        }
    }
    var path: [String] {
        switch self {
        case .scan: return ["current_media", "scan", "recoverable_media", "recover_to"]
        case .comparison: return ["tools_menu", "compare"]
        case .dates: return ["files", "year_range"]
        case .browser: return ["files"]
        case .playback: return ["settings", "autoplay_on_open"]
        case .windows: return ["settings", "preview_window_size"]
        case .duplicates: return ["files", "dupe_title", "dupe_scan"]
        case .vision: return ["local_vision", "analyze_media"]
        }
    }
    var shortcuts: [(keys: String, action: String)] {
        switch self {
        case .scan: return [("⌘N", "new_scan"), ("⌘O", "open_job")]
        case .browser: return [("←", "previous_media"), ("→", "next_media"), ("⌘C", "copy_file"), ("esc", "close")]
        case .windows: return [("⇧⌘N", "new_gallery_window"), ("⌥⌘0", "recenter_preview")]
        default: return []
        }
    }
    private static let pages: I18n.Table = {
        guard let url = Bundle.main.url(forResource: "manual", withExtension: "json", subdirectory: "Localizations"),
              let data = try? Data(contentsOf: url), let pages = try? JSONDecoder().decode(I18n.Table.self, from: data) else { return [:] }
        return pages
    }()
    func bodyText(_ language: InterfaceLanguage) -> String { I18n.text(rawValue, language: language, table: Self.pages) }
    func matches(_ query: String, language: InterfaceLanguage) -> Bool {
        guard !query.isEmpty else { return true }
        let labels = ([heading] + path + shortcuts.map(\.action)).map { I18n.text($0, language: language) }
        return (labels + [bodyText(language)]).contains { $0.localizedStandardContains(query) }
    }
}

private final class ManualNavigation: ObservableObject {
    @Published var query = ""
    @Published var selection = ManualTopic.scan
}

private struct FeatureManual: View {
    @ObservedObject var model: AppModel
    private var language: InterfaceLanguage { model.language }
    @StateObject private var navigation = ManualNavigation()
    private func t(_ key: String) -> String { I18n.text(key, language: language) }

    var body: some View {
        let query = navigation.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let topics = ManualTopic.allCases.filter { $0.matches(query, language: language) }
        let current = topics.contains(navigation.selection) ? navigation.selection : topics.first
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(t("manual_find"), text: $navigation.query).textFieldStyle(.plain)
                        .accessibilityIdentifier("manual-search")
                    if !navigation.query.isEmpty {
                        Button { navigation.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel(t("cancel"))
                    }
                }.padding(7).background(.white).border(.gray.opacity(0.4))
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(topics) { topic in
                            Button { navigation.selection = topic } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: topic.icon).frame(width: 18)
                                    Text(t(topic.heading)).multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }.padding(.horizontal, 8).padding(.vertical, 7).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).foregroundStyle(topic == current ? .white : xpInk)
                            .background(topic == current ? xpBlue : .clear)
                            .accessibilityAddTraits(topic == current ? .isSelected : [])
                            .accessibilityIdentifier("manual-topic-" + topic.rawValue)
                        }
                    }
                }
            }.padding(12).frame(width: 212).background(xpCream)
            Divider()
            if let topic = current {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        Label(t(topic.heading), systemImage: topic.icon).font(.title2.bold()).foregroundStyle(xpBlue)
                            .accessibilityAddTraits(.isHeader)
                        if topic.path.count > 1 {
                            Text(topic.path.map(t).joined(separator: language.isRTL ? "  ←  " : "  →  "))
                                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        }
                        Divider()
                        Text(topic.bodyText(language)).lineSpacing(5).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        if !topic.shortcuts.isEmpty {
                            Divider()
                            ForEach(topic.shortcuts, id: \.keys) { shortcut in
                                HStack(spacing: 12) {
                                    Text(shortcut.keys).font(.system(.callout, design: .monospaced))
                                        .padding(.horizontal, 5).frame(minWidth: 52).padding(.vertical, 3)
                                        .background(xpCream).border(.gray.opacity(0.4))
                                    Text(t(shortcut.action)).font(.callout)
                                }
                            }
                        }
                    }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
                }.id(topic).accessibilityIdentifier("manual-article")
            } else {
                Text(t("manual_no_results")).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(.system(size: 14)).foregroundStyle(xpInk).background(.white)
        .environment(\.layoutDirection, language.isRTL ? .rightToLeft : .leftToRight).preferredColorScheme(.light)
    }
}

@MainActor enum FeatureManualWindow {
    static func open(_ model: AppModel) {
        XPUtilityWindow.open("feature-manual", model: model, titleKey: "feature_manual", icon: "book",
                             size: NSSize(width: 840, height: 580), minimum: NSSize(width: 440, height: 280)) {
            FeatureManual(model: model)
        }
    }
}
