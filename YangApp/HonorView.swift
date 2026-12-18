import SwiftUI
import UIKit

/// 荣耀工作台: 知识库 (the owner's personal knowledge base —
/// categories + full-text search + in-app add/edit/delete,
/// stored in the cloud catalog so it grows without an app
/// release), 门店 (inventory / operations / costs), 分析
/// (computed locally). iOS owner token only, like drive/remote.
struct HonorView: View {
    var onBack: () -> Void

    @StateObject private var toast = ToastCenter()
    @State private var unlocked: Bool?
    @State private var tab: Tab = .catalog
    // Offline-first: the whole catalog + store live in a local
    // database file on the phone (downloaded once, then kept
    // current by version check). Browsing, category filtering
    // and full-text search all run locally — zero network wait,
    // works offline. The server stays the source of truth.
    @State private var db: HonorLocalDB? = HonorLocalDB.load()
    @State private var entries: [HonorSummary] = []
    @State private var totalEntries: Int = 0
    @State private var visibleCount = 50
    @State private var syncing = false
    @State private var syncFailed = false
    @State private var searchTask: Task<Void, Never>?
    @State private var store = HonorLocalDB.load()?.store
        ?? HonorStoreData()

    private var categories: [HonorCategoryMeta] {
        (db?.categories ?? []).map {
            HonorCategoryMeta(id: $0.id, name: $0.name,
                              items: $0.items.count)
        }
    }
    private var catalogNote: String { db?.note ?? "" }
    private var catalogUpdated: String { db?.updatedAt ?? "" }
    @State private var loading = false
    @State private var loadFailed = false
    @State private var saving = false
    @State private var search = ""
    @State private var categoryID = "home"
    @State private var prefs = HonorPrefs.load()
    @State private var selectedFilter: String?
    @State private var detailEntry: HonorSummary?
    @State private var collapsedGroups: Set<String> = []
    @State private var entryForm: EditingEntry?
    @State private var savingCatalog = false
    @State private var form: FormKind?
    @State private var showSearch = false
    @State private var showUpload = false
    @State private var updateAlert: String?
    @FocusState private var searchFocused: Bool
    @State private var pendingDelete: PendingDelete?
    @State private var syncQueued = false
    /// Book reading: sections expanded to full text inline.
    @State private var expandedEntries: Set<String> = []

    private enum Tab: String, CaseIterable {
        case catalog = "知识库"
        case store = "门店"
        case analysis = "分析"
    }

    private enum FormKind: Identifiable {
        case inventory, operation, cost
        var id: Self { self }
    }

    private struct EditingEntry: Identifiable {
        var categoryID: String
        var item: HonorItem?
        var id: String { item?.id ?? "new" }
    }

    private enum PendingDelete: Identifiable {
        case inventory(Int), operation(Int), cost(Int)
        case catalog(String)
        var id: String {
            switch self {
            case .inventory(let i): return "inventory-\(i)"
            case .operation(let i): return "operation-\(i)"
            case .cost(let i): return "cost-\(i)"
            case .catalog(let id): return "catalog-" + id
            }
        }
        var label: String {
            switch self {
            case .inventory: return "这条库存"
            case .operation: return "这条经营记录"
            case .cost: return "这条成本记录"
            case .catalog: return "这条知识条目"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            NativePageHeader(title: "荣耀工作台", onBack: onBack) {
                if unlocked == true {
                    HStack(spacing: 8) {
                        headerButton("arrow.up.circle", "上传") {
                            showUpload = true
                        }
                    }
                }
            }
            Group {
                if unlocked == nil {
                    Spacer()
                    ProgressView().tint(YangTheme.secondary)
                    Spacer()
                } else if unlocked == false {
                    AuthGateView(title: "荣耀工作台") {
                        unlocked = true
                        Task { await load() }
                    }
                } else {
                    content
                }
            }
        }
        .background(YangBackground())
        .toastOverlay(toast)
        .task {
            applyLocal()
            guard unlocked == nil else { return }
            let ok = await YangAPI.ensureSession()
            unlocked = ok
            if ok { await load() }
        }
        .sheet(isPresented: $showUpload) {
            HonorUploadSheet(lastUpload: db?.lastUploadSummary)
                .yangThemeScheme()
        }
        .alert("资料库有更新", isPresented: Binding(
            get: { updateAlert != nil },
            set: { if !$0 { updateAlert = nil } })) {
            Button("知道了", role: .cancel) { updateAlert = nil }
        } message: {
            Text(updateAlert ?? "")
        }
        .sheet(item: $detailEntry) { entry in
            HonorEntryDetail(
                entry: entry,
                text: db?.item(id: entry.id)?.body ?? entry.excerpt,
                isFavorite: prefs.favorites.contains(entry.id),
                onFavorite: { toggleFavorite(entry.id) },
                onEdit: {
                    detailEntry = nil
                    Task { await editEntry(entry) }
                },
                onDelete: {
                    detailEntry = nil
                    pendingDelete = .catalog(entry.id)
                })
                .yangThemeScheme()
        }
        .sheet(item: $form) { kind in
            formSheet(kind)
                .yangThemeScheme()
        }
        .sheet(item: $entryForm) { editing in
            HonorEntryForm(
                categories: categories,
                initialCategoryID: editing.categoryID,
                item: editing.item,
                onSave: { targetCategoryID, item in
                    entryForm = nil
                    saveEntry(item,
                              toCategory: targetCategoryID)
                },
                onCancel: { entryForm = nil })
                .yangThemeScheme()
        }
        .alert(
            "删除\(pendingDelete?.label ?? "")？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } })) {
            Button("删除", role: .destructive) {
                if let pendingDelete { delete(pendingDelete) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            tabBar
                .padding(.horizontal, YangLayout.margin)
                .padding(.vertical, 8)
            ScrollView {
                VStack(alignment: .leading,
                       spacing: YangLayout.sectionGap) {
                    if loading && categories.isEmpty {
                        skeleton
                    } else if loadFailed && categories.isEmpty {
                        emptyText("读取失败，下拉重试")
                    } else {
                        switch tab {
                        case .catalog: catalogTab
                        case .store: storeTab
                        case .analysis: analysisTab
                        }
                    }
                }
                .yangPageColumn()
                .padding(.top, 8)
            }
            .scrollIndicators(.hidden)
            .refreshable { await load() }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button {
                    withAnimation(YangMotion.quick) { tab = item }
                    YangAPI.haptic()
                } label: {
                    Text(item.rawValue)
                        .font(.subheadline.weight(
                            tab == item ? .semibold : .medium))
                        .foregroundStyle(YangTheme.text)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background {
                            if tab == item {
                                Capsule(style: .continuous)
                                    .fill(YangTheme.accent
                                        .opacity(0.18))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .glassCapsule(interactive: false)
    }

    private func headerButton(
        _ icon: String, _ label: String,
        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(YangTheme.text)
                .frame(width: 38, height: 38)
                .glassCapsule()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(YangTheme.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
    }

    // MARK: - 知识库

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ProgressView().tint(YangTheme.secondary)
                Text("正在加载知识库…")
                    .font(.subheadline)
                    .foregroundStyle(YangTheme.secondary)
            }
            ForEach(0..<5, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(YangTheme.secondary.opacity(0.18))
                        .frame(width: 160, height: 16)
                    RoundedRectangle(cornerRadius: 6)
                        .fill(YangTheme.secondary.opacity(0.12))
                        .frame(height: 12)
                    RoundedRectangle(cornerRadius: 6)
                        .fill(YangTheme.secondary.opacity(0.12))
                        .frame(width: 220, height: 12)
                }
                .padding(YangLayout.cardHorizontal)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(radius: YangLayout.radiusCard)
            }
        }
        .padding(.top, 12)
    }

    private var isSearching: Bool {
        !search.trimmingCharacters(in: .whitespaces).isEmpty
    }

    @ViewBuilder
    private var catalogTab: some View {
        HStack(spacing: 8) {
            searchField
            Button {
                entryForm = EditingEntry(
                    categoryID: categories.contains(
                        where: { $0.id == categoryID })
                        ? categoryID
                        : (categories.first?.id ?? ""),
                    item: nil)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(YangTheme.text)
                    .frame(width: 42, height: 42)
                    .glassCapsule()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("新增条目")
            .disabled(categories.isEmpty || savingCatalog)
        }
        syncStatusLine
        if loading && categories.isEmpty {
            HStack(spacing: 8) {
                Spacer()
                ProgressView().tint(YangTheme.secondary)
                Text("正在下载资料库到本地…")
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
                Spacer()
            }
            .padding(.vertical, 24)
        } else if isSearching {
            entryList(title: "搜索结果 · \(totalEntries) 条（清空搜索回目录）")
        } else if categoryID == "home" {
            catalogHome
        } else {
            categoryPage
        }
    }

    // MARK: 目录首页: 收藏/最近/常用置顶 + 大类分组

    private var favoriteEntries: [HonorSummary] {
        prefs.favorites.compactMap { summary(id: $0) }
    }
    private var recentEntries: [HonorSummary] {
        prefs.recents.compactMap { summary(id: $0) }
    }
    private func summary(id: String) -> HonorSummary? {
        guard let db else { return nil }
        for category in db.categories {
            if let item = category.items.first(
                where: { $0.id == id }) {
                return HonorSummary(
                    id: item.id, title: item.title,
                    series: item.series, tags: item.tags,
                    excerpt: String(item.body.prefix(120)),
                    source: item.source, updated: item.updated,
                    category: category.id,
                    categoryName: category.name)
            }
        }
        return nil
    }

    @ViewBuilder
    private var catalogHome: some View {
        bookHeader
        if !favoriteEntries.isEmpty {
            pinnedSection("收藏", icon: "star.fill",
                          entries: favoriteEntries,
                          pageID: "fav")
        }
        if !recentEntries.isEmpty {
            pinnedSection("最近看过", icon: "clock",
                          entries: recentEntries,
                          pageID: "recent")
        }
        let frequent = categories
            .filter { (prefs.categoryOpens[$0.id] ?? 0) > 0 }
            .sorted {
                (prefs.categoryOpens[$0.id] ?? 0)
                    > (prefs.categoryOpens[$1.id] ?? 0)
            }
            .prefix(6)
        if !frequent.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                YangSectionTitle("常用分类")
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        ForEach(Array(frequent)) { category in
                            Button {
                                openCategory(category.id)
                            } label: {
                                Text(category.name)
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(YangTheme.text)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .glassCapsule(
                                        tint: YangTheme.accent
                                            .opacity(0.16))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
            }
        }
        ForEach(Array(catalogGroups.enumerated()),
                id: \.element.name) { index, group in
            groupSection(group, chapter: index + 1)
        }
        Text([catalogNote,
              catalogUpdated.isEmpty
                  ? "" : "资料更新 \(catalogUpdated)"]
            .filter { !$0.isEmpty }
            .joined(separator: "\n"))
            .font(.footnote)
            .foregroundStyle(YangTheme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Book cover + table of contents header (2026-12-18):
    /// the catalog reads like a book -- chapters, sections,
    /// continue-reading -- not a list of separate cards.
    private var bookHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "book.closed.fill")
                    .font(.title3)
                    .foregroundStyle(YangTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("荣耀知识库")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(YangTheme.text)
                    Text("\(categories.count) 类 · \(categories.reduce(0) { $0 + $1.items }) 条 · 目录")
                        .font(.footnote)
                        .foregroundStyle(YangTheme.secondary)
                }
                Spacer()
            }
            if let last = recentEntries.first {
                Button {
                    detailEntry = last
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bookmark.fill")
                            .font(.caption)
                        Text("继续阅读：\(last.title)")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(YangTheme.accent)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(YangLayout.cardHorizontal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: YangLayout.radiusCard)
    }

    private func pinnedSection(_ title: String, icon: String,
                               entries: [HonorSummary],
                               pageID: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                YangSectionTitle(title)
                Spacer()
                if entries.count > 5 {
                    Button("全部 \(entries.count)") {
                        categoryID = pageID
                        selectedFilter = nil
                        visibleCount = 50
                        applyLocal()
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(YangTheme.accent)
                    .buttonStyle(.plain)
                }
            }
            entryRows(Array(entries.prefix(5)),
                      showCategory: true)
        }
    }

    private struct CatalogGroup {
        var name: String
        var icon: String
        var categories: [HonorCategoryMeta]
        var total: Int { categories.reduce(0) { $0 + $1.items } }
    }

    /// 31 个分类归到 6 个大类, 目录一眼扫完; 新分类按
    /// 关键词自动落组, 落不了进「其他」.
    private var catalogGroups: [CatalogGroup] {
        let defs: [(String, String, [String])] = [
            ("产品", "iphone",
             ["机型", "平板", "笔记本", "穿戴", "配件",
              "技术", "MagicOS", "构建"]),
            ("销售", "bubble.left.and.bubble.right",
             ["话术", "异议", "成交", "竞品"]),
            ("门店经营", "storefront",
             ["经营", "运营SOP", "陈列", "库存", "数据分析",
              "渠道", "团购", "线上"]),
            ("团队", "person.2",
             ["员工", "培训", "KPI", "薪酬", "考核"]),
            ("用户与服务", "heart",
             ["售后", "保修", "以旧换新", "分期", "客户",
              "私域", "社群", "直播", "客诉"]),
            ("品牌", "flag", ["发展史", "新闻", "动向"]),
        ]
        var used: Set<String> = []
        var groups: [CatalogGroup] = []
        for (name, icon, keys) in defs {
            let cats = categories.filter { category in
                !used.contains(category.id) && keys.contains {
                    category.name.contains($0)
                }
            }
            cats.forEach { used.insert($0.id) }
            if !cats.isEmpty {
                groups.append(CatalogGroup(
                    name: name, icon: icon, categories: cats))
            }
        }
        let rest = categories.filter { !used.contains($0.id) }
        if !rest.isEmpty {
            groups.append(CatalogGroup(
                name: "其他", icon: "square.grid.2x2",
                categories: rest))
        }
        return groups
    }

    private func groupSection(_ group: CatalogGroup,
                              chapter: Int) -> some View {
        let collapsed = collapsedGroups.contains(group.name)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(YangMotion.quick) {
                    if collapsed {
                        collapsedGroups.remove(group.name)
                    } else {
                        collapsedGroups.insert(group.name)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: group.icon)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(YangTheme.accent)
                        .frame(width: 22)
                    Text("第\(chapter)章 · \(group.name)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(YangTheme.text)
                    Text("\(group.categories.count) 类 · \(group.total) 条")
                        .font(.caption)
                        .foregroundStyle(YangTheme.secondary)
                    Spacer()
                    Image(systemName: collapsed
                          ? "chevron.down" : "chevron.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(YangTheme.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !collapsed {
                VStack(spacing: 0) {
                    ForEach(Array(group.categories.enumerated()),
                            id: \.element.id) { index, category in
                        Button {
                            openCategory(category.id)
                        } label: {
                            HStack(spacing: 10) {
                                Text(category.name)
                                    .font(.subheadline)
                                    .foregroundStyle(YangTheme.text)
                                Text(String(repeating: "·",
                                            count: 40))
                                    .font(.caption)
                                    .foregroundStyle(
                                        YangTheme.secondary
                                            .opacity(0.5))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                                    .clipped()
                                Text("\(category.items)")
                                    .font(.footnote)
                                    .foregroundStyle(
                                        YangTheme.secondary)
                                    .monospacedDigit()
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(
                                        .semibold))
                                    .foregroundStyle(
                                        YangTheme.secondary)
                            }
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if index < group.categories.count - 1 {
                            YangRowDivider()
                        }
                    }
                }
                .yangGroupedCard()
            }
        }
    }

    private func openCategory(_ id: String) {
        categoryID = id
        selectedFilter = nil
        visibleCount = 50
        prefs.categoryOpens[id, default: 0] += 1
        prefs.save()
        YangAPI.haptic()
        applyLocal()
    }

    // MARK: 分类页: 系列分组 + 标签筛选 + 紧凑列表

    private var pageTitle: String {
        switch categoryID {
        case "fav": return "收藏"
        case "recent": return "最近看过"
        default:
            return categories.first { $0.id == categoryID }?
                .name ?? "知识库"
        }
    }

    @ViewBuilder
    private var categoryPage: some View {
        HStack(spacing: 8) {
            Button {
                categoryID = "home"
                selectedFilter = nil
                applyLocal()
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.semibold))
                    Text("目录")
                        .font(.subheadline.weight(.medium))
                }
                .foregroundStyle(YangTheme.accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text(pageTitle)
                .font(.headline)
                .foregroundStyle(YangTheme.text)
            Text("\(totalEntries) 条")
                .font(.footnote)
                .foregroundStyle(YangTheme.secondary)
            Spacer()
        }
        filterChips
        entryList(title: nil)
    }

    /// 分类内快速定位: 系列/标签高频项一排胶囊.
    @ViewBuilder
    private var filterChips: some View {
        let filters = categoryFilters
        if filters.count > 1 {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    filterChip(nil, "全部")
                    ForEach(filters, id: \.self) { filter in
                        filterChip(filter, filter)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var categoryFilters: [String] {
        guard let db,
              let category = db.categories.first(
                where: { $0.id == categoryID })
        else { return [] }
        var counts: [String: Int] = [:]
        for item in category.items {
            if !item.series.isEmpty {
                counts[item.series, default: 0] += 1
            }
            for tag in item.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .filter { $0.value >= 2 }
            .sorted { $0.value > $1.value }
            .prefix(14)
            .map(\.key)
    }

    private func filterChip(_ value: String?,
                            _ name: String) -> some View {
        let active = selectedFilter == value
        return Button {
            selectedFilter = value
            visibleCount = 50
            YangAPI.haptic()
            applyLocal()
        } label: {
            Text(name)
                .font(.footnote.weight(
                    active ? .semibold : .medium))
                .foregroundStyle(YangTheme.text)
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .glassCapsule(
                    tint: active
                        ? YangTheme.accent.opacity(0.20) : nil)
        }
        .buttonStyle(.plain)
    }

    // MARK: 紧凑条目列表

    @ViewBuilder
    private func entryList(title: String?) -> some View {
        if let title {
            Text(title)
                .font(.footnote)
                .foregroundStyle(YangTheme.secondary)
        }
        if entries.isEmpty {
            emptyText(isSearching ? "没有搜到相关条目"
                                  : "这里还没有条目")
        } else if isSearching {
            searchPreview
        } else if categoryID == "fav"
                    || categoryID == "recent" {
            entryRows(entries, showCategory: true)
        } else {
            readingView
        }
        if entries.count < totalEntries {
            Button("加载更多（\(entries.count)/\(totalEntries)）") {
                loadMore()
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(YangTheme.accent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .buttonStyle(.plain)
        }
    }

    /// Category = one chapter read continuously: sections
    /// flow in a single page (title + body), expand inline,
    /// no per-entry cards (2026-12-18).
    private var readingView: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()),
                    id: \.element.id) { index, entry in
                readingSection(entry)
                    .onAppear {
                        if entry.id == entries.last?.id {
                            loadMore()
                        }
                    }
                if index < entries.count - 1 {
                    YangRowDivider()
                        .padding(.vertical, 14)
                }
            }
        }
        .padding(YangLayout.cardHorizontal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: YangLayout.radiusCard)
    }

    private func readingSection(_ entry: HonorSummary)
        -> some View {
        let body = db?.item(id: entry.id)?.body ?? entry.excerpt
        let expanded = expandedEntries.contains(entry.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(entry.title)
                    .font(.headline)
                    .foregroundStyle(YangTheme.text)
                if prefs.favorites.contains(entry.id) {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(YangTheme.accent)
                }
                Spacer(minLength: 4)
                Button {
                    toggleFavorite(entry.id)
                } label: {
                    Image(systemName: prefs.favorites
                        .contains(entry.id)
                        ? "star.fill" : "star")
                        .font(.footnote)
                        .foregroundStyle(YangTheme.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收藏")
            }
            let meta = metaText(entry, showCategory: false)
            if !meta.isEmpty {
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(YangTheme.accent)
            }
            Text(body)
                .font(.subheadline)
                .foregroundStyle(YangTheme.text.opacity(0.88))
                .lineSpacing(4)
                .lineLimit(expanded ? nil : 6)
                .textSelection(.enabled)
            HStack(spacing: 16) {
                if body.count > 220 {
                    Button(expanded ? "收起" : "展开全文") {
                        if expanded {
                            expandedEntries.remove(entry.id)
                        } else {
                            expandedEntries.insert(entry.id)
                        }
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(YangTheme.accent)
                    .buttonStyle(.plain)
                }
                Button("详情") {
                    prefs.recents.removeAll { $0 == entry.id }
                    prefs.recents.insert(entry.id, at: 0)
                    prefs.recents = Array(
                        prefs.recents.prefix(50))
                    prefs.save()
                    detailEntry = entry
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(YangTheme.secondary)
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Search preview grouped by category: one block per
    /// category, title + two-line excerpt, tap for detail.
    private var searchPreview: some View {
        let groups = Dictionary(grouping: entries,
                                by: \.categoryName)
        return VStack(alignment: .leading,
                      spacing: YangLayout.sectionGap) {
            ForEach(groups.keys.sorted(), id: \.self) { name in
                VStack(alignment: .leading, spacing: 8) {
                    YangSectionTitle(
                        "\(name) · \(groups[name]?.count ?? 0) 条")
                    entryRows(groups[name] ?? [],
                              showCategory: false)
                }
            }
        }
    }

    private func seriesGroups(
        _ list: [HonorSummary]
    ) -> [(name: String, entries: [HonorSummary])] {
        var order: [String] = []
        var map: [String: [HonorSummary]] = [:]
        for entry in list {
            let key = entry.series.isEmpty ? "其他" : entry.series
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(entry)
        }
        return order.map { (name: $0, entries: map[$0] ?? []) }
    }

    private func entryRows(_ list: [HonorSummary],
                           showCategory: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(list.enumerated()),
                    id: \.element.id) { index, entry in
                entryRow(entry, showCategory: showCategory)
                    .onAppear {
                        if entry.id == entries.last?.id {
                            loadMore()
                        }
                    }
                if index < list.count - 1 {
                    YangRowDivider()
                }
            }
        }
        .yangGroupedCard()
    }

    private func entryRow(_ entry: HonorSummary,
                          showCategory: Bool) -> some View {
        Button {
            prefs.recents.removeAll { $0 == entry.id }
            prefs.recents.insert(entry.id, at: 0)
            prefs.recents = Array(prefs.recents.prefix(50))
            prefs.save()
            detailEntry = entry
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(YangTheme.text)
                            .lineLimit(1)
                        if prefs.favorites.contains(entry.id) {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(YangTheme.accent)
                        }
                    }
                    let meta = metaText(entry,
                                        showCategory: showCategory)
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.caption)
                            .foregroundStyle(YangTheme.accent)
                            .lineLimit(1)
                    }
                    if !entry.excerpt.isEmpty {
                        Text(entry.excerpt)
                            .font(.footnote)
                            .foregroundStyle(YangTheme.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(YangTheme.secondary)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func metaText(_ entry: HonorSummary,
                          showCategory: Bool) -> String {
        ([showCategory ? entry.categoryName : "",
          entry.series] + entry.tags.prefix(3))
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func toggleFavorite(_ id: String) {
        if prefs.favorites.contains(id) {
            prefs.favorites.removeAll { $0 == id }
        } else {
            prefs.favorites.insert(id, at: 0)
        }
        prefs.save()
        YangAPI.haptic()
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(YangTheme.secondary)
            TextField("搜标题、正文、标签", text: $search)
                .font(.subheadline)
                .foregroundStyle(YangTheme.text)
                .autocorrectionDisabled()
                .focused($searchFocused)
                .onChange(of: search) { _ in scheduleSearch() }
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(YangTheme.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .glassCapsule(interactive: false)
    }

    // MARK: - 门店

    @ViewBuilder
    private var storeTab: some View {
        if store.inventory.isEmpty && store.operations.isEmpty
            && store.costs.isEmpty {
            VStack(spacing: 6) {
                Text("还没有门店数据")
                    .font(.headline)
                    .foregroundStyle(YangTheme.text)
                Text("点各小节右上角 + 录入，保存在服务器")
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .glassCard(radius: YangLayout.radiusCard)
        }
        storeSection("库存", add: { form = .inventory }) {
            if store.inventory.isEmpty {
                emptyText("暂无库存")
            } else {
                groupedRows(store.inventory.count) { index in
                    let item = store.inventory[index]
                    storeRow(
                        title: [item.model, item.variant, item.color]
                            .filter { !$0.isEmpty }
                            .joined(separator: " "),
                        detail: inventoryDetail(item),
                        trailing: "\(item.qty) 台",
                        delete: {
                            pendingDelete = .inventory(index)
                        })
                }
            }
        }
        storeSection("经营", add: { form = .operation }) {
            if store.operations.isEmpty {
                emptyText("暂无经营记录")
            } else {
                groupedRows(store.operations.count) { index in
                    let item = store.operations[index]
                    storeRow(
                        title: item.date.isEmpty ? "经营" : item.date,
                        detail: ["\(item.salesQty) 台", item.note]
                            .filter { !$0.isEmpty }
                            .joined(separator: " · "),
                        trailing: money(item.salesAmount),
                        delete: {
                            pendingDelete = .operation(index)
                        })
                }
            }
        }
        storeSection("成本", add: { form = .cost }) {
            if store.costs.isEmpty {
                emptyText("暂无成本记录")
            } else {
                groupedRows(store.costs.count) { index in
                    let item = store.costs[index]
                    storeRow(
                        title: item.item,
                        detail: [item.date, item.note]
                            .filter { !$0.isEmpty }
                            .joined(separator: " · "),
                        trailing: money(item.amount),
                        delete: { pendingDelete = .cost(index) })
                }
            }
        }
    }

    private func inventoryDetail(
        _ item: HonorStoreData.InventoryItem) -> String {
        var parts: [String] = []
        if item.cost > 0 { parts.append("成本 \(money(item.cost))") }
        if item.price > 0 { parts.append("售价 \(money(item.price))") }
        if item.qty <= 2 { parts.append("低库存") }
        if !item.note.isEmpty { parts.append(item.note) }
        return parts.joined(separator: " · ")
    }

    private func storeSection<Content: View>(
        _ title: String, add: @escaping () -> Void,
        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                YangSectionTitle(title)
                Spacer()
                Button(action: add) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(YangTheme.text)
                        .frame(width: 30, height: 30)
                        .glassCapsule()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("新增\(title)")
                .disabled(saving)
            }
            content()
        }
    }

    private func groupedRows<Row: View>(
        _ count: Int,
        @ViewBuilder row: @escaping (Int) -> Row) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                row(index)
                if index < count - 1 {
                    YangRowDivider()
                }
            }
        }
        .yangGroupedCard()
    }

    private func storeRow(title: String, detail: String,
                          trailing: String,
                          delete: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(YangTheme.text)
                    .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(YangTheme.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Text(trailing)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(YangTheme.text)
                .lineLimit(1)
            Button(action: delete) {
                Image(systemName: "trash")
                    .font(.footnote)
                    .foregroundStyle(YangTheme.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除")
            .disabled(saving)
        }
        .padding(.vertical, YangLayout.rowVertical)
    }

    // MARK: - 分析

    private var totalQty: Int {
        store.inventory.reduce(0) { $0 + $1.qty }
    }
    private var inventoryCost: Double {
        store.inventory.reduce(0) { $0 + Double($1.qty) * $1.cost }
    }
    private var inventoryRetail: Double {
        store.inventory.reduce(0) { $0 + Double($1.qty) * $1.price }
    }
    private var lowStock: [HonorStoreData.InventoryItem] {
        store.inventory.filter { $0.qty <= 2 }
    }
    private var totalSalesQty: Int {
        store.operations.reduce(0) { $0 + $1.salesQty }
    }
    private var totalSales: Double {
        store.operations.reduce(0) { $0 + $1.salesAmount }
    }
    private var totalCosts: Double {
        store.costs.reduce(0) { $0 + $1.amount }
    }

    @ViewBuilder
    private var analysisTab: some View {
        if store.inventory.isEmpty && store.operations.isEmpty
            && store.costs.isEmpty {
            emptyText("先在「门店」录入数据，这里自动计算")
        } else {
            section("库存") {
                metricCard([
                    ("库存总台数", "\(totalQty) 台"),
                    ("库存成本总值", money(inventoryCost)),
                    ("库存零售总值", money(inventoryRetail)),
                    ("低库存（≤2台）", "\(lowStock.count) 项"),
                ])
            }
            if !lowStock.isEmpty {
                section("低库存提醒") {
                    groupedRows(lowStock.count) { index in
                        let item = lowStock[index]
                        HStack {
                            Text([item.model, item.variant,
                                  item.color]
                                .filter { !$0.isEmpty }
                                .joined(separator: " "))
                                .font(.subheadline)
                                .foregroundStyle(YangTheme.text)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("\(item.qty) 台")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(YangTheme.accent)
                        }
                        .padding(.vertical, YangLayout.rowVertical)
                    }
                }
            }
            section("经营") {
                metricCard([
                    ("总销售额", money(totalSales)),
                    ("总销售台数", "\(totalSalesQty) 台"),
                    ("成本合计", money(totalCosts)),
                    ("毛利估算（销售额－成本）",
                     money(totalSales - totalCosts)),
                ])
            }
        }
    }

    private func metricCard(_ rows: [(String, String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()),
                    id: \.offset) { index, row in
                HStack {
                    Text(row.0)
                        .font(.subheadline)
                        .foregroundStyle(YangTheme.secondary)
                    Spacer(minLength: 8)
                    Text(row.1)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(YangTheme.text)
                        .monospacedDigit()
                }
                .padding(.vertical, YangLayout.rowVertical)
                if index < rows.count - 1 {
                    YangRowDivider()
                }
            }
        }
        .yangGroupedCard()
    }

    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            YangSectionTitle(title)
            content()
        }
    }

    private func money(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits =
            value.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 2
        let number = formatter.string(
            from: NSNumber(value: abs(value))) ?? "0"
        return (value < 0 ? "-¥" : "¥") + number
    }

    // MARK: - Forms

    @ViewBuilder
    private func formSheet(_ kind: FormKind) -> some View {
        switch kind {
        case .inventory:
            HonorInventoryForm { item in
                form = nil
                store.inventory.append(item)
                saveStore()
            } onCancel: { form = nil }
        case .operation:
            HonorOperationForm { item in
                form = nil
                store.operations.append(item)
                saveStore()
            } onCancel: { form = nil }
        case .cost:
            HonorCostForm { item in
                form = nil
                store.costs.append(item)
                saveStore()
            } onCancel: { form = nil }
        }
    }

    private func delete(_ pending: PendingDelete) {
        switch pending {
        case .inventory(let i) where store.inventory.indices.contains(i):
            store.inventory.remove(at: i)
        case .operation(let i) where store.operations.indices.contains(i):
            store.operations.remove(at: i)
        case .cost(let i) where store.costs.indices.contains(i):
            store.costs.remove(at: i)
        case .catalog(let id):
            deleteEntry(id)
            return
        default:
            return
        }
        saveStore()
    }

    // MARK: - Data

    /// Local query: category filter or full-text search over
    /// the downloaded database. Instant, no network.
    private func applyLocal() {
        guard let db else { entries = []; totalEntries = 0; return }
        let query = search.trimmingCharacters(in: .whitespaces)
            .lowercased()
        func make(_ category: HonorCategory,
                  _ item: HonorItem) -> HonorSummary {
            HonorSummary(
                id: item.id, title: item.title,
                series: item.series, tags: item.tags,
                excerpt: String(item.body.prefix(120)),
                source: item.source, updated: item.updated,
                category: category.id,
                categoryName: category.name)
        }
        var hits: [HonorSummary] = []
        if query.isEmpty, categoryID == "home" {
            entries = []
            totalEntries = db.total
            return
        }
        if query.isEmpty,
           categoryID == "fav" || categoryID == "recent" {
            let ids = categoryID == "fav"
                ? prefs.favorites : prefs.recents
            hits = ids.compactMap { summary(id: $0) }
        } else {
            for category in db.categories {
                if query.isEmpty, category.id != categoryID {
                    continue
                }
                for item in category.items {
                    if !query.isEmpty {
                        let haystack = (item.title + " "
                            + item.series + " "
                            + item.tags.joined(separator: " ")
                            + " " + item.body).lowercased()
                        guard haystack.contains(query)
                        else { continue }
                    } else if let filter = selectedFilter,
                              item.series != filter,
                              !item.tags.contains(filter) {
                        continue
                    }
                    hits.append(make(category, item))
                }
            }
        }
        totalEntries = hits.count
        entries = Array(hits.prefix(visibleCount))
    }

    private var syncStatusLine: some View {
        HStack(spacing: 6) {
            if syncing {
                ProgressView().tint(YangTheme.secondary)
                    .controlSize(.small)
                Text(db == nil ? "正在下载资料库到本地…"
                               : "正在同步更新…")
            } else if let db {
                Image(systemName: syncFailed
                      ? "wifi.slash" : "checkmark.circle")
                Text(syncFailed
                     ? "离线 · 本地资料 \(db.total) 条"
                     : "已同步 · 本地资料 \(db.total) 条"
                       + (db.syncedAtText.isEmpty
                          ? "" : " · \(db.syncedAtText)"))
            } else {
                Image(systemName: "wifi.slash")
                Text("尚未下载资料库，联网后自动同步")
            }
            Spacer()
        }
        .font(.footnote)
        .foregroundStyle(YangTheme.secondary)
    }

    /// Version check against the cloud database: unchanged
    /// costs ~100 bytes; changed downloads the new snapshot
    /// (gzip) into the local database. Runs on entry and on
    /// pull-to-refresh; browsing never waits for it.
    private func load(announce: Bool = true) async {
        // Serialize syncs: entry load + pull-refresh + the
        // reload after a save used to overlap and race the
        // local database. A call during a sync queues one
        // more pass instead of being dropped.
        if syncing {
            syncQueued = true
            return
        }
        syncing = true
        defer { syncing = false }
        repeat {
            syncQueued = false
            await syncOnce(announce: announce)
        } while syncQueued
    }

    private func syncOnce(announce: Bool) async {
        loading = db == nil
        defer { loading = false }
        do {
            let result = try await YangAPI.decode(
                HonorSyncResult.self,
                "/api/honor/sync?version=\(db?.version ?? "")",
                authorized: true)
            if !result.upToDate, let categories = result.categories {
                let hadLocal = db != nil
                let fresh = HonorLocalDB(
                    version: result.version,
                    syncedAt: Date().timeIntervalSince1970,
                    updatedAt: result.updatedAt,
                    note: result.note ?? "",
                    total: result.total,
                    categories: categories,
                    store: result.store ?? store,
                    lastUploadSummary: result.lastUpload?.summary)
                fresh.save()
                db = fresh
                store = fresh.store
                YangAPI.diag("honor_sync_done",
                             "total=\(fresh.total)")
                // Announce a genuinely new library once per
                // version — not after the owner's own save,
                // and not again on every re-entry.
                let alertedKey = "honor-alerted-version"
                if announce, hadLocal,
                   UserDefaults.standard.string(
                       forKey: alertedKey) != fresh.version {
                    UserDefaults.standard.set(
                        fresh.version, forKey: alertedKey)
                    var message = "已自动同步到本地：共 "
                        + "\(fresh.total) 条资料。"
                    if let last = result.lastUpload {
                        message += "\n最近上传分析：\(last.summary)"
                    }
                    updateAlert = message
                }
            } else if var current = db {
                current.syncedAt = Date().timeIntervalSince1970
                current.save()
                db = current
            }
            syncFailed = false
            loadFailed = false
            applyLocal()
        } catch {
            syncFailed = true
            loadFailed = db == nil
            YangAPI.diag("honor_sync_failed",
                         YangAPI.friendly(error))
            applyLocal()
        }
    }

    private func loadMore() {
        guard entries.count < totalEntries else { return }
        visibleCount += 50
        applyLocal()
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            visibleCount = 50
            applyLocal()
        }
    }

    private func editEntry(_ entry: HonorSummary) async {
        entryForm = EditingEntry(
            categoryID: entry.category,
            item: db?.item(id: entry.id) ?? HonorItem(
                id: entry.id, title: entry.title,
                series: entry.series, tags: entry.tags,
                body: entry.excerpt, source: entry.source,
                updated: entry.updated))
    }

    private func saveEntry(_ item: HonorItem,
                           toCategory targetID: String) {
        guard !savingCatalog else { return }
        savingCatalog = true
        Task {
            defer { savingCatalog = false }
            do {
                // Upsert dedupes by category+title; delete the
                // old row first so title/category edits move.
                if entries.contains(where: { $0.id == item.id }) {
                    _ = try await YangAPI.data(YangAPI.request(
                        "/api/honor/catalog/delete",
                        method: "POST",
                        body: ["ids": [item.id]],
                        authorized: true))
                }
                _ = try await YangAPI.data(YangAPI.request(
                    "/api/honor/catalog/items", method: "POST",
                    body: ["items": [[
                        "id": item.id, "category": targetID,
                        "title": item.title,
                        "series": item.series,
                        "tags": item.tags, "body": item.body,
                        "source": item.source,
                        "updated": item.updated]]],
                    authorized: true))
                toast.show("已保存到知识库")
                YangAPI.haptic()
                YangAPI.diag("honor_entry_saved", targetID)
                await load(announce: false)
            } catch {
                toast.show("保存失败：" + YangAPI.friendly(error))
                YangAPI.diag("honor_entry_save_failed",
                             YangAPI.friendly(error))
            }
        }
    }

    private func deleteEntry(_ id: String) {
        entries.removeAll { $0.id == id }
        totalEntries = max(0, totalEntries - 1)
        Task {
            do {
                _ = try await YangAPI.data(YangAPI.request(
                    "/api/honor/catalog/delete", method: "POST",
                    body: ["ids": [id]], authorized: true))
                toast.show("已删除")
                YangAPI.diag("honor_entry_deleted")
                await load(announce: false)
            } catch {
                toast.show("删除失败：" + YangAPI.friendly(error)
                           + "，正在重新读取")
                YangAPI.diag("honor_entry_delete_failed",
                             YangAPI.friendly(error))
                await load(announce: false)
            }
        }
    }

    private func saveStore() {
        guard !saving else { return }
        saving = true
        let snapshot = store
        Task {
            defer { saving = false }
            do {
                var request = YangAPI.request(
                    "/api/honor/store", method: "POST",
                    authorized: true)
                request.setValue("application/json",
                                 forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder()
                    .encode(snapshot)
                let data = try await YangAPI.data(request)
                store = try JSONDecoder().decode(
                    HonorStoreData.self, from: data)
                if var current = db {
                    current.store = store
                    current.save()
                    db = current
                }
                toast.show("已保存")
                YangAPI.haptic()
                YangAPI.diag("honor_store_saved")
            } catch {
                toast.show("保存失败：" + YangAPI.friendly(error)
                           + "，正在重新读取")
                YangAPI.diag("honor_store_save_failed",
                             YangAPI.friendly(error))
                await load(announce: false)
            }
        }
    }
}

// MARK: - Models

struct HonorCatalog: Codable {
    var updatedAt: String = ""
    var note: String = ""
    var categories: [HonorCategory] = []

    enum CodingKeys: String, CodingKey {
        case updatedAt = "updated_at"
        case note, categories
    }

    init() {}

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        updatedAt = try box.decodeIfPresent(
            String.self, forKey: .updatedAt) ?? ""
        note = try box.decodeIfPresent(
            String.self, forKey: .note) ?? ""
        categories = try box.decodeIfPresent(
            [HonorCategory].self, forKey: .categories) ?? []
    }
}

struct HonorCategory: Codable, Identifiable {
    var id: String
    var name: String
    var items: [HonorItem] = []

    init(id: String, name: String, items: [HonorItem] = []) {
        self.id = id
        self.name = name
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case id, name, items
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decodeIfPresent(String.self, forKey: .id)
            ?? UUID().uuidString
        name = try box.decodeIfPresent(String.self, forKey: .name)
            ?? ""
        items = try box.decodeIfPresent(
            [HonorItem].self, forKey: .items) ?? []
    }
}

struct HonorItem: Codable, Identifiable {
    var id: String
    var title: String
    var series: String = ""
    var tags: [String] = []
    var body: String = ""
    var source: String = ""
    var updated: String = ""

    init(id: String = UUID().uuidString, title: String,
         series: String = "", tags: [String] = [],
         body: String = "", source: String = "",
         updated: String = "") {
        self.id = id
        self.title = title
        self.series = series
        self.tags = tags
        self.body = body
        self.source = source
        self.updated = updated
    }

    enum CodingKeys: String, CodingKey {
        case id, title, series, tags, body, source, updated
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decodeIfPresent(String.self, forKey: .id)
            ?? UUID().uuidString
        title = try box.decodeIfPresent(
            String.self, forKey: .title) ?? ""
        series = try box.decodeIfPresent(
            String.self, forKey: .series) ?? ""
        tags = try box.decodeIfPresent(
            [String].self, forKey: .tags) ?? []
        body = try box.decodeIfPresent(
            String.self, forKey: .body) ?? ""
        source = try box.decodeIfPresent(
            String.self, forKey: .source) ?? ""
        updated = try box.decodeIfPresent(
            String.self, forKey: .updated) ?? ""
    }
}

struct HonorCategoryMeta: Codable, Identifiable {
    var id: String
    var name: String
    var items: Int = 0
}

struct HonorStats: Codable {
    var updatedAt: String = ""
    var perCategory: [HonorCategoryMeta] = []
    enum CodingKeys: String, CodingKey {
        case updatedAt = "updated_at"
        case perCategory = "per_category"
    }
}

struct HonorSummary: Codable, Identifiable {
    var id: String
    var title: String
    var series: String = ""
    var tags: [String] = []
    var excerpt: String = ""
    var source: String = ""
    var updated: String = ""
    var category: String = ""
    var categoryName: String = ""
    enum CodingKeys: String, CodingKey {
        case id, title, series, tags, excerpt, source,
             updated, category
        case categoryName = "category_name"
    }
}

struct HonorPage: Codable {
    var updatedAt: String = ""
    var note: String = ""
    var total: Int = 0
    var items: [HonorSummary] = []
    enum CodingKeys: String, CodingKey {
        case updatedAt = "updated_at"
        case note, total, items
    }
}

struct HonorSearchResult: Codable {
    var count: Int = 0
    var items: [HonorSummary] = []
}

/// Local database: full catalog + store snapshot downloaded
/// from the cloud, kept in Application Support. First entry
/// downloads it whole; later entries version-check and only
/// re-download when the cloud changed. All browsing/search
/// reads this file, so it is instant and works offline.
struct HonorLocalDB: Codable {
    var version: String
    var syncedAt: Double
    var updatedAt: String
    var note: String
    var total: Int
    var categories: [HonorCategory]
    var store: HonorStoreData
    var lastUploadSummary: String? = nil

    var syncedAtText: String {
        guard syncedAt > 0 else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(
            from: Date(timeIntervalSince1970: syncedAt))
    }

    func item(id: String) -> HonorItem? {
        for category in categories {
            if let hit = category.items.first(
                where: { $0.id == id }) { return hit }
        }
        return nil
    }

    private static var fileURL: URL? {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask).first?
            .appendingPathComponent("honor-db.json")
    }

    static func load() -> HonorLocalDB? {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL)
        else { return nil }
        return try? JSONDecoder().decode(
            HonorLocalDB.self, from: data)
    }

    func save() {
        guard let fileURL = Self.fileURL,
              let data = try? JSONEncoder().encode(self)
        else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

struct HonorLastUpload: Codable {
    var kind: String = ""
    var filename: String = ""
    var summary: String = ""
    var at: Int = 0
}

struct HonorSyncResult: Codable {
    var upToDate: Bool
    var version: String
    var total: Int
    var updatedAt: String
    var note: String?
    var categories: [HonorCategory]?
    var store: HonorStoreData?
    var lastUpload: HonorLastUpload?
    enum CodingKeys: String, CodingKey {
        case upToDate = "up_to_date"
        case version, total, note, categories, store
        case updatedAt = "updated_at"
        case lastUpload = "last_upload"
    }
}

struct HonorStoreData: Codable {
    var inventory: [InventoryItem] = []
    var operations: [OperationItem] = []
    var costs: [CostItem] = []
    var updatedAt: Int = 0

    enum CodingKeys: String, CodingKey {
        case inventory, operations, costs
        case updatedAt = "updated_at"
    }

    struct InventoryItem: Codable {
        var model: String
        var variant: String
        var color: String
        var qty: Int
        var cost: Double
        var price: Double
        var note: String
    }

    struct OperationItem: Codable {
        var date: String
        var salesQty: Int
        var salesAmount: Double
        var note: String

        enum CodingKeys: String, CodingKey {
            case date
            case salesQty = "sales_qty"
            case salesAmount = "sales_amount"
            case note
        }
    }

    struct CostItem: Codable {
        var date: String
        var item: String
        var amount: Double
        var note: String
    }
}

// MARK: - Entry forms

private struct HonorFormShell<Content: View>: View {
    var title: String
    var canSave: Bool
    var onSave: () -> Void
    var onCancel: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            YangBackground()
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button("取消", action: onCancel)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(YangTheme.secondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .glassCapsule()
                        .buttonStyle(.plain)
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(YangTheme.text)
                    Spacer()
                    Button("保存", action: onSave)
                        .font(.subheadline.weight(.semibold))
                        .yangGlassButton(prominent: true)
                        .disabled(!canSave)
                }
                .padding(.horizontal, YangLayout.margin)
                .padding(.vertical, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        content()
                    }
                    .yangPageColumn()
                    .padding(.top, 4)
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

private struct HonorField: View {
    var label: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            YangSectionTitle(label)
            TextField(label, text: $text)
                .font(.subheadline)
                .foregroundStyle(YangTheme.text)
                .keyboardType(keyboard)
                .autocorrectionDisabled(keyboard != .default)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .glassCard(radius: YangLayout.radiusRow)
        }
    }
}

private func honorToday() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: Date())
}

private func honorNumber(_ text: String) -> Double {
    Double(text.trimmingCharacters(in: .whitespaces)) ?? 0
}

private struct HonorInventoryForm: View {
    var onSave: (HonorStoreData.InventoryItem) -> Void
    var onCancel: () -> Void
    @State private var model = ""
    @State private var variant = ""
    @State private var color = ""
    @State private var qty = ""
    @State private var cost = ""
    @State private var price = ""
    @State private var note = ""

    var body: some View {
        HonorFormShell(
            title: "新增库存",
            canSave: !model.trimmingCharacters(
                in: .whitespaces).isEmpty,
            onSave: {
                onSave(.init(
                    model: model.trimmingCharacters(
                        in: .whitespaces),
                    variant: variant.trimmingCharacters(
                        in: .whitespaces),
                    color: color.trimmingCharacters(
                        in: .whitespaces),
                    qty: max(0, Int(honorNumber(qty))),
                    cost: max(0, honorNumber(cost)),
                    price: max(0, honorNumber(price)),
                    note: note.trimmingCharacters(
                        in: .whitespaces)))
            },
            onCancel: onCancel) {
            HonorField(label: "机型", text: $model)
            HonorField(label: "版本（如 12+256）", text: $variant)
            HonorField(label: "颜色", text: $color)
            HonorField(label: "数量（台）", text: $qty,
                       keyboard: .numberPad)
            HonorField(label: "进货成本（元/台）", text: $cost,
                       keyboard: .decimalPad)
            HonorField(label: "售价（元/台）", text: $price,
                       keyboard: .decimalPad)
            HonorField(label: "备注", text: $note)
        }
    }
}

private struct HonorOperationForm: View {
    var onSave: (HonorStoreData.OperationItem) -> Void
    var onCancel: () -> Void
    @State private var date = honorToday()
    @State private var salesQty = ""
    @State private var salesAmount = ""
    @State private var note = ""

    var body: some View {
        HonorFormShell(
            title: "新增经营记录", canSave: true,
            onSave: {
                onSave(.init(
                    date: date.trimmingCharacters(
                        in: .whitespaces),
                    salesQty: max(0, Int(honorNumber(salesQty))),
                    salesAmount: max(0, honorNumber(salesAmount)),
                    note: note.trimmingCharacters(
                        in: .whitespaces)))
            },
            onCancel: onCancel) {
            HonorField(label: "日期（yyyy-MM-dd）", text: $date)
            HonorField(label: "销售台数", text: $salesQty,
                       keyboard: .numberPad)
            HonorField(label: "销售额（元）", text: $salesAmount,
                       keyboard: .decimalPad)
            HonorField(label: "备注", text: $note)
        }
    }
}

private struct HonorCostForm: View {
    var onSave: (HonorStoreData.CostItem) -> Void
    var onCancel: () -> Void
    @State private var date = honorToday()
    @State private var item = ""
    @State private var amount = ""
    @State private var note = ""

    var body: some View {
        HonorFormShell(
            title: "新增成本",
            canSave: !item.trimmingCharacters(
                in: .whitespaces).isEmpty,
            onSave: {
                onSave(.init(
                    date: date.trimmingCharacters(
                        in: .whitespaces),
                    item: item.trimmingCharacters(
                        in: .whitespaces),
                    amount: max(0, honorNumber(amount)),
                    note: note.trimmingCharacters(
                        in: .whitespaces)))
            },
            onCancel: onCancel) {
            HonorField(label: "日期（yyyy-MM-dd）", text: $date)
            HonorField(label: "项目（如 房租/工资）", text: $item)
            HonorField(label: "金额（元）", text: $amount,
                       keyboard: .decimalPad)
            HonorField(label: "备注", text: $note)
        }
    }
}


// MARK: - Knowledge entry form (新增/编辑条目)

private struct HonorEntryForm: View {
    var categories: [HonorCategoryMeta]
    var initialCategoryID: String
    var item: HonorItem?
    var onSave: (String, HonorItem) -> Void
    var onCancel: () -> Void

    @State private var categoryID: String
    @State private var title: String
    @State private var series: String
    @State private var tags: String
    @State private var bodyText: String
    @State private var source: String

    init(categories: [HonorCategoryMeta],
         initialCategoryID: String,
         item: HonorItem?,
         onSave: @escaping (String, HonorItem) -> Void,
         onCancel: @escaping () -> Void) {
        self.categories = categories
        self.initialCategoryID = initialCategoryID
        self.item = item
        self.onSave = onSave
        self.onCancel = onCancel
        _categoryID = State(initialValue: initialCategoryID)
        _title = State(initialValue: item?.title ?? "")
        _series = State(initialValue: item?.series ?? "")
        _tags = State(initialValue:
            (item?.tags ?? []).joined(separator: " "))
        _bodyText = State(initialValue: item?.body ?? "")
        _source = State(initialValue: item?.source ?? "")
    }

    var body: some View {
        HonorFormShell(
            title: item == nil ? "新增条目" : "编辑条目",
            canSave: !title.trimmingCharacters(
                in: .whitespaces).isEmpty,
            onSave: {
                let tagList = tags
                    .split(whereSeparator: {
                        $0 == " " || $0 == "，" || $0 == ","
                            || $0 == "、"
                    })
                    .map(String.init)
                onSave(categoryID, HonorItem(
                    id: item?.id ?? UUID().uuidString,
                    title: title.trimmingCharacters(
                        in: .whitespaces),
                    series: series.trimmingCharacters(
                        in: .whitespaces),
                    tags: tagList,
                    body: bodyText.trimmingCharacters(
                        in: .whitespacesAndNewlines),
                    source: source.trimmingCharacters(
                        in: .whitespaces).isEmpty
                        ? "门店实战整理"
                        : source.trimmingCharacters(
                            in: .whitespaces),
                    updated: honorToday()))
            },
            onCancel: onCancel) {
            VStack(alignment: .leading, spacing: 6) {
                YangSectionTitle("分类")
                Picker("分类", selection: $categoryID) {
                    ForEach(categories) { category in
                        Text(category.name).tag(category.id)
                    }
                }
                .pickerStyle(.menu)
                .tint(YangTheme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .glassCard(radius: YangLayout.radiusRow)
            }
            HonorField(label: "标题", text: $title)
            HonorField(label: "系列（可空）", text: $series)
            HonorField(label: "标签（空格分隔）", text: $tags)
            VStack(alignment: .leading, spacing: 6) {
                YangSectionTitle("正文")
                TextEditor(text: $bodyText)
                    .font(.subheadline)
                    .foregroundStyle(YangTheme.text)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 180)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .glassCard(radius: YangLayout.radiusRow)
            }
            HonorField(label: "来源", text: $source)
        }
    }
}

/// Background sync: piggybacks on the existing BGAppRefresh
/// task so the local database is already current when the
/// owner opens 荣耀工作台. Version check only when unchanged.
enum HonorBackgroundSync {
    static func run() async {
        guard YangAPI.deviceToken != nil else { return }
        let current = HonorLocalDB.load()
        guard let result = try? await YangAPI.decode(
            HonorSyncResult.self,
            "/api/honor/sync?version=\(current?.version ?? "")",
            authorized: true),
            !result.upToDate,
            let categories = result.categories else { return }
        HonorLocalDB(
            version: result.version,
            syncedAt: Date().timeIntervalSince1970,
            updatedAt: result.updatedAt,
            note: result.note ?? "",
            total: result.total,
            categories: categories,
            store: result.store ?? current?.store
                ?? HonorStoreData(),
            lastUploadSummary: result.lastUpload?.summary).save()
    }
}


/// Upload: generate a short-lived web upload link (drag /
/// pick / paste-a-URL on any computer), copy or share it.
/// Uploaded spreadsheets/documents are analyzed server-side
/// and flow back through the normal sync.
private struct HonorUploadSheet: View {
    var lastUpload: String?
    @Environment(\.dismiss) private var dismiss
    @State private var link: HonorUploadLink?
    @State private var generating = false
    @State private var failed = false
    @State private var copied = false

    var body: some View {
        ZStack {
            YangBackground()
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("上传资料")
                        .font(.headline)
                        .foregroundStyle(YangTheme.text)
                    Spacer()
                    Button("完成") { dismiss() }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(YangTheme.secondary)
                        .buttonStyle(.plain)
                }
                Text("生成上传链接，在电脑浏览器打开：拖拽上传、点击选择、或粘贴下载链接抓取。表格自动分析入库（库存/经营/成本），文档自动入知识库，分析结果同步回这里。")
                    .font(.subheadline)
                    .foregroundStyle(YangTheme.secondary)
                    .lineSpacing(3)
                if let link {
                    Text(link.url)
                        .font(.footnote)
                        .foregroundStyle(YangTheme.text)
                        .textSelection(.enabled)
                        .padding(14)
                        .frame(maxWidth: .infinity,
                               alignment: .leading)
                        .glassCard(radius: YangLayout.radiusRow)
                    Text("链接 \(link.expiresHours) 小时内有效，最多上传 50 次。")
                        .font(.footnote)
                        .foregroundStyle(YangTheme.secondary)
                    HStack(spacing: 10) {
                        Button(copied ? "已复制" : "复制链接") {
                            UIPasteboard.general.string = link.url
                            copied = true
                            YangAPI.haptic()
                        }
                        .font(.subheadline.weight(.semibold))
                        .yangGlassButton(prominent: true)
                        ShareLink(item: link.url) {
                            Text("分享")
                                .font(.subheadline.weight(.semibold))
                        }
                        .yangGlassButton()
                    }
                } else {
                    Button(generating ? "生成中…" : "生成上传链接") {
                        generate()
                    }
                    .font(.subheadline.weight(.semibold))
                    .yangGlassButton(prominent: true)
                    .disabled(generating)
                    if failed {
                        Text("生成失败，检查网络后重试")
                            .font(.footnote)
                            .foregroundStyle(YangTheme.accent)
                    }
                }
                if let lastUpload, !lastUpload.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        YangSectionTitle("最近上传分析")
                        Text(lastUpload)
                            .font(.subheadline)
                            .foregroundStyle(YangTheme.text)
                            .lineSpacing(3)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity,
                           alignment: .leading)
                    .glassCard(radius: YangLayout.radiusRow)
                }
                Spacer()
            }
            .padding(YangLayout.margin)
        }
        .presentationDetents([.medium, .large])
    }

    private func generate() {
        generating = true
        failed = false
        Task {
            defer { generating = false }
            do {
                let data = try await YangAPI.data(YangAPI.request(
                    "/api/honor/upload-link", method: "POST",
                    body: [:], authorized: true))
                link = try JSONDecoder().decode(
                    HonorUploadLink.self, from: data)
                YangAPI.diag("honor_upload_link_created")
            } catch {
                failed = true
                YangAPI.diag("honor_upload_link_failed",
                             YangAPI.friendly(error))
            }
        }
    }
}

struct HonorUploadLink: Codable {
    var url: String
    var expiresAt: Int
    var expiresHours: Int
    enum CodingKeys: String, CodingKey {
        case url
        case expiresAt = "expires_at"
        case expiresHours = "expires_hours"
    }
}


/// 浏览偏好: 收藏 / 最近看过 / 常用分类, 只存本机.
struct HonorPrefs: Codable {
    var favorites: [String] = []
    var recents: [String] = []
    var categoryOpens: [String: Int] = [:]

    private static let key = "honor-prefs-v1"

    static func load() -> HonorPrefs {
        guard let data = UserDefaults.standard.data(forKey: key),
              let prefs = try? JSONDecoder().decode(
                HonorPrefs.self, from: data)
        else { return HonorPrefs() }
        return prefs
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

/// 条目详情: 全文 + 收藏/编辑/删除, 列表只放摘要.
private struct HonorEntryDetail: View {
    var entry: HonorSummary
    var text: String
    var isFavorite: Bool
    var onFavorite: () -> Void
    var onEdit: () -> Void
    var onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var favorite: Bool

    init(entry: HonorSummary, text: String, isFavorite: Bool,
         onFavorite: @escaping () -> Void,
         onEdit: @escaping () -> Void,
         onDelete: @escaping () -> Void) {
        self.entry = entry
        self.text = text
        self.isFavorite = isFavorite
        self.onFavorite = onFavorite
        self.onEdit = onEdit
        self.onDelete = onDelete
        _favorite = State(initialValue: isFavorite)
    }

    var body: some View {
        ZStack {
            YangBackground()
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button("关闭") { dismiss() }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(YangTheme.secondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .glassCapsule()
                        .buttonStyle(.plain)
                    Spacer()
                    Button {
                        favorite.toggle()
                        onFavorite()
                    } label: {
                        Image(systemName: favorite
                              ? "star.fill" : "star")
                            .font(.system(size: 15,
                                          weight: .medium))
                            .foregroundStyle(favorite
                                ? YangTheme.accent
                                : YangTheme.text)
                            .frame(width: 38, height: 38)
                            .glassCapsule()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(favorite ? "取消收藏" : "收藏")
                    Button(action: onEdit) {
                        Image(systemName: "pencil")
                            .font(.system(size: 14,
                                          weight: .medium))
                            .foregroundStyle(YangTheme.text)
                            .frame(width: 38, height: 38)
                            .glassCapsule()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("编辑条目")
                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 14,
                                          weight: .medium))
                            .foregroundStyle(YangTheme.secondary)
                            .frame(width: 38, height: 38)
                            .glassCapsule()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除条目")
                }
                .padding(.horizontal, YangLayout.margin)
                .padding(.vertical, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(entry.title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(YangTheme.text)
                        let meta = ([entry.categoryName,
                                     entry.series] + entry.tags)
                            .filter { !$0.isEmpty }
                            .joined(separator: " · ")
                        if !meta.isEmpty {
                            Text(meta)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(YangTheme.accent)
                        }
                        if !text.isEmpty {
                            Text(text)
                                .font(.subheadline)
                                .foregroundStyle(YangTheme.text)
                                .lineSpacing(4)
                                .textSelection(.enabled)
                        }
                        let source = [entry.source,
                            entry.updated.isEmpty
                                ? "" : "更新 \(entry.updated)"]
                            .filter { !$0.isEmpty }
                            .joined(separator: " · ")
                        if !source.isEmpty {
                            Text("来源：" + source)
                                .font(.caption2)
                                .foregroundStyle(
                                    YangTheme.secondary)
                        }
                    }
                    .yangPageColumn()
                    .padding(.top, 4)
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}
