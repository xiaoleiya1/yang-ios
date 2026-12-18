import SwiftUI

// MARK: - Model

struct LedgerEntry: Codable, Identifiable, Equatable {
    var id: String
    var type: String          // "expense" | "income"
    var amount: Double        // yuan, > 0
    var category: String
    var note: String
    var at: Double            // epoch seconds
    var date: Date { Date(timeIntervalSince1970: at) }
}

struct LedgerData: Codable {
    var entries: [LedgerEntry] = []
    var expenseCategories: [String] = LedgerData.defaultExpense
    var incomeCategories: [String] = LedgerData.defaultIncome
    var updatedAt: Double = 0
    static let defaultExpense = ["餐饮", "交通", "购物", "居住",
                                 "娱乐", "医疗", "学习", "通讯",
                                 "人情", "其他"]
    static let defaultIncome = ["工资", "奖金", "副业", "理财",
                                "红包", "其他"]
    enum CodingKeys: String, CodingKey {
        case entries
        case expenseCategories = "expense_categories"
        case incomeCategories = "income_categories"
        case updatedAt = "updated_at"
    }
}

/// Server is the source of truth; a local cache renders instantly
/// and offline adds queue up and sync on next open.
@MainActor
final class LedgerStore: ObservableObject {
    static let shared = LedgerStore()
    @Published var data = LedgerData()
    @Published var syncing = false
    @Published var message: String?
    private let cacheKey = "yang-ledger-cache"
    private let pendingKey = "yang-ledger-pending"

    /// Deep-link / shortcut add waiting for the page to appear.
    static var pendingAdd: [String: String]?

    init() {
        if let raw = UserDefaults.standard.data(forKey: cacheKey),
           let cached = try? JSONDecoder().decode(LedgerData.self,
                                                  from: raw) {
            data = cached
        }
    }

    private func cache() {
        if let raw = try? JSONEncoder().encode(data) {
            UserDefaults.standard.set(raw, forKey: cacheKey)
        }
    }

    func refresh() async {
        syncing = true
        defer { syncing = false }
        await flushPending()
        do {
            let fresh = try await YangAPI.decode(
                LedgerData.self, "/api/accounting", authorized: true)
            data = fresh
            cache()
        } catch {
            YangAPI.diag("accounting_load_failed",
                         YangAPI.friendly(error))
            // Cache stays on screen; only say so if empty,
            // otherwise the stale numbers look current.
            message = data.entries.isEmpty
                ? "加载失败：" + YangAPI.friendly(error)
                    + "，下拉重试"
                : "同步失败，显示的是本地记录"
        }
    }

    @discardableResult
    func add(type: String, amount: Double, category: String,
             note: String, at: Date = Date()) async -> Bool {
        let entry = LedgerEntry(
            id: UUID().uuidString, type: type, amount: amount,
            category: category, note: note,
            at: at.timeIntervalSince1970)
        data.entries.insert(entry, at: 0)
        data.entries.sort { $0.at > $1.at }
        cache()
        let body: [String: Any] = ["id" : entry.id, "type" : type,
                                   "amount" : amount,
                                   "category" : category,
                                   "note" : note, "at" : entry.at]
        do {
            _ = try await YangAPI.json("/api/accounting/add",
                                       method: "POST", body: body,
                                       authorized: true)
            message = type == "income" ? "已记收入" : "已记支出"
            YangAPI.diag("accounting_add_done", type)
            return true
        } catch {
            queuePending(body)
            message = "已记本地，联网后同步"
            YangAPI.diag("accounting_add_queued",
                         type + " " + YangAPI.friendly(error))
            return true
        }
    }

    func delete(_ entry: LedgerEntry) async {
        data.entries.removeAll { $0.id == entry.id }
        cache()
        do {
            _ = try await YangAPI.json("/api/accounting/delete",
                                       method: "POST",
                                       body: ["id" : entry.id],
                                       authorized: true)
            message = "已删除"
        } catch {
            // Not silent: the server still has it and the
            // next refresh brings it back.
            message = "删除未同步，联网后下拉刷新再删"
            YangAPI.diag("accounting_delete_failed",
                         YangAPI.friendly(error))
        }
    }

    func saveCategories(expense: [String], income: [String]) async {
        data.expenseCategories = expense
        data.incomeCategories = income
        cache()
        do {
            _ = try await YangAPI.json(
                "/api/accounting/categories", method: "POST",
                body: ["expense_categories" : expense,
                       "income_categories" : income],
                authorized: true)
        } catch {
            message = "分类未同步，联网后重新保存"
            YangAPI.diag("accounting_categories_failed",
                         YangAPI.friendly(error))
        }
    }

    private func queuePending(_ body: [String: Any]) {
        var list = UserDefaults.standard.array(forKey: pendingKey)
            as? [[String: Any]] ?? []
        list.append(body)
        UserDefaults.standard.set(list, forKey: pendingKey)
    }

    private func flushPending() async {
        let list = UserDefaults.standard.array(forKey: pendingKey)
            as? [[String: Any]] ?? []
        guard !list.isEmpty else { return }
        var left: [[String: Any]] = []
        for body in list {
            do {
                _ = try await YangAPI.json("/api/accounting/add",
                                           method: "POST", body: body,
                                           authorized: true)
            } catch { left.append(body) }
        }
        UserDefaults.standard.set(left, forKey: pendingKey)
        if left.count < list.count {
            YangAPI.diag("accounting_pending_flushed",
                         "sent=\(list.count - left.count) "
                         + "left=\(left.count)")
        } else if !left.isEmpty {
            YangAPI.diag("accounting_pending_stuck",
                         "left=\(left.count)")
        }
    }

    /// Handle yang://accounting/add?type=&amount=&category=&note=
    func handlePendingAdd() async {
        guard let p = Self.pendingAdd else { return }
        Self.pendingAdd = nil
        let type = p["type"] == "income" ? "income" : "expense"
        guard let amount = Double(p["amount"] ?? ""), amount > 0
        else { return }
        let cats = type == "income" ? data.incomeCategories
                                    : data.expenseCategories
        let category = (p["category"]?.isEmpty == false)
            ? p["category"]! : (cats.first ?? "其他")
        await add(type: type, amount: amount, category: category,
                  note: p["note"] ?? "")
    }
}

// MARK: - Page

struct AccountingView: View {
    var onClose: () -> Void
    @ObservedObject private var store = LedgerStore.shared
    @State private var showAdd = false
    @State private var addType = "expense"
    @State private var summaryPage = 0
    @State private var showCategories = false
    @State private var month = Date()

    private var monthEntries: [LedgerEntry] {
        let cal = Calendar.current
        return store.data.entries.filter {
            cal.isDate($0.date, equalTo: month, toGranularity: .month)
        }
    }
    private var income: Double {
        monthEntries.filter { $0.type == "income" }
            .reduce(0) { $0 + $1.amount }
    }
    private var expense: Double {
        monthEntries.filter { $0.type != "income" }
            .reduce(0) { $0 + $1.amount }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: YangLayout.gap) {
                    header
                    summaryCard
                    categoryBars
                    list
                }
                .padding(.horizontal, YangLayout.margin)
                .padding(.bottom, 110)
            }
            .refreshable { await store.refresh() }
            addButton
        }
        .task {
            await store.refresh()
            await store.handlePendingAdd()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .yangOpenURL)) { _ in
            Task { await store.handlePendingAdd() }
        }
        .sheet(isPresented: $showAdd) {
            QuickAddView(store: store, initialType: addType) { showAdd = false }
                .yangThemeScheme()
        }
        .sheet(isPresented: $showCategories) {
            CategoryManageView(store: store) { showCategories = false }
                .yangThemeScheme()
        }
        .overlay(alignment: .top) {
            if let message = store.message {
                Text(message)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
                    .task(id: message) {
                        // id: a newer message restarts the
                        // timer instead of being cleared early
                        // by the previous message's sleep.
                        try? await Task.sleep(
                            nanoseconds: message.contains("失败")
                                || message.contains("未同步")
                                ? 3_600_000_000 : 1_800_000_000)
                        if store.message == message {
                            store.message = nil
                        }
                    }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { onClose() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(YangTheme.cardFill, in: Circle())
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")
            Text("记账").font(.title2.weight(.bold))
            if store.syncing {
                ProgressView().controlSize(.small)
            }
            Spacer()
            Button { showCategories = true } label: {
                Image(systemName: "tag")
                    .frame(width: 40, height: 40)
                    .background(YangTheme.cardFill, in: Circle())
            }
        }
        .foregroundStyle(YangTheme.text)
        .padding(.top, 12)
    }

    private var todayEntries: [LedgerEntry] {
        store.data.entries.filter {
            Calendar.current.isDateInToday($0.date) }
    }
    private func sum(_ entries: [LedgerEntry], _ type: String) -> Double {
        entries.filter { $0.type == type }.reduce(0) { $0 + $1.amount }
    }
    private var summaryCard: some View {
        TabView(selection: $summaryPage) {
            summaryPageView(title: "今天",
                            income: sum(todayEntries, "income"),
                            expense: sum(todayEntries, "expense"))
                .tag(0)
            summaryPageView(title: monthText, income: income,
                            expense: expense, monthNav: true)
                .tag(1)
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .frame(height: 150)
    }
    private func summaryPageView(title: String, income: Double,
                                 expense: Double,
                                 monthNav: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if monthNav {
                    Button { shiftMonth(-1) } label: {
                        Image(systemName: "chevron.left") }
                }
                Text(title).font(.headline)
                if monthNav {
                    Button { shiftMonth(1) } label: {
                        Image(systemName: "chevron.right") }
                }
                Spacer()
                Text("结余 \(money(income - expense))")
                    .font(.headline)
                    .foregroundStyle(income >= expense
                                     ? YangTheme.accent : .red)
            }
            HStack(spacing: 12) {
                stat("收入", income, YangTheme.accent)
                stat("支出", expense, YangTheme.text)
            }
            Spacer(minLength: 18)
        }
        .padding(18)
        .background(YangTheme.cardFill,
                    in: RoundedRectangle(cornerRadius: YangLayout.radiusHero))
        .padding(.horizontal, 2)
    }

    private func stat(_ label: String, _ value: Double,
                      _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption)
                .foregroundStyle(YangTheme.secondary)
            Text(money(value))
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var categoryBars: some View {
        let grouped = Dictionary(grouping: monthEntries.filter {
            $0.type != "income"
        }, by: \.category)
            .map { ($0.key, $0.value.reduce(0) { $0 + $1.amount }) }
            .sorted { $0.1 > $1.1 }
        if !grouped.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("支出分类").font(.headline)
                ForEach(grouped, id: \.0) { name, value in
                    HStack(spacing: 10) {
                        Text(name).frame(width: 52, alignment: .leading)
                        GeometryReader { geo in
                            Capsule().fill(YangTheme.accent.opacity(0.55))
                                .frame(width: max(6, geo.size.width
                                    * value / max(expense, 1)))
                        }
                        .frame(height: 8)
                        Text(money(value))
                            .font(.subheadline)
                            .foregroundStyle(YangTheme.secondary)
                    }
                    .font(.subheadline)
                }
            }
            .padding(18)
            .background(YangTheme.cardFill,
                        in: RoundedRectangle(
                            cornerRadius: YangLayout.radiusCard))
        }
    }

    @ViewBuilder private var list: some View {
        if monthEntries.isEmpty {
            Text("这个月还没有记录，点下面记一笔")
                .foregroundStyle(YangTheme.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
        } else {
            let groups = Dictionary(grouping: monthEntries) {
                Calendar.current.startOfDay(for: $0.date)
            }.sorted { $0.key > $1.key }
            ForEach(groups, id: \.key) { day, entries in
                VStack(alignment: .leading, spacing: 0) {
                    Text(dayText(day))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(YangTheme.secondary)
                        .padding(.bottom, 6)
                    ForEach(entries) { entry in
                        HStack(spacing: 12) {
                            Text(entry.category)
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(YangTheme.accent.opacity(0.14),
                                            in: Capsule())
                            Text(entry.note.isEmpty ? "—" : entry.note)
                                .foregroundStyle(YangTheme.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text((entry.type == "income" ? "+" : "−")
                                 + money(entry.amount))
                                .font(.body.weight(.semibold))
                                .foregroundStyle(entry.type == "income"
                                                 ? YangTheme.accent
                                                 : YangTheme.text)
                        }
                        .padding(.vertical, 9)
                        .contextMenu {
                            Button(role: .destructive) {
                                Task { await store.delete(entry) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                        if entry.id != entries.last?.id {
                            YangRowDivider()
                        }
                    }
                }
                .padding(16)
                .background(YangTheme.cardFill,
                            in: RoundedRectangle(
                                cornerRadius: YangLayout.radiusCard))
            }
        }
    }

    private var shortcutHelp: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("快捷指令").font(.headline)
            Text("打开「快捷指令」App，新建指令，添加动作时搜 YANG，选「记支出」或「记收入」，填金额/分类/备注即可；也可以用打开 URL：yang://accounting/add?type=expense&amount=35&category=餐饮&note=午饭")
                .font(.footnote)
                .foregroundStyle(YangTheme.secondary)
        }
        .padding(16)
        .background(YangTheme.cardFill,
                    in: RoundedRectangle(cornerRadius: YangLayout.radiusCard))
    }

    private var addButton: some View {
        HStack(spacing: 12) {
            Button { addType = "expense"; showAdd = true } label: {
                Text("记").font(.headline).foregroundStyle(YangTheme.onAccent)
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                    .background(YangTheme.accent, in: Capsule())
            }
            Button { addType = "income"; showAdd = true } label: {
                Text("收").font(.headline).foregroundStyle(YangTheme.text)
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                    .background(YangTheme.cardFill, in: Capsule())
            }
        }
        .padding(.horizontal, YangLayout.margin)
        .padding(.bottom, 26)
    }

    private var monthText: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月"
        return f.string(from: month)
    }
    private func dayText(_ day: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f.string(from: day)
    }
    private func shiftMonth(_ delta: Int) {
        month = Calendar.current.date(byAdding: .month, value: delta,
                                      to: month) ?? month
    }
    private func money(_ value: Double) -> String {
        "¥" + String(format: value.truncatingRemainder(dividingBy: 1) == 0
                     ? "%.0f" : "%.2f", value)
    }
}

// MARK: - Quick add (big keypad)

struct QuickAddView: View {
    @ObservedObject var store: LedgerStore
    var initialType = "expense"
    var onDone: () -> Void
    @State private var type = "expense"
    @State private var amountText = ""
    @State private var category = ""
    @State private var note = ""

    private var categories: [String] {
        type == "income" ? store.data.incomeCategories
                         : store.data.expenseCategories
    }

    var body: some View {
        VStack(spacing: 16) {
            Picker("", selection: $type) {
                Text("支出").tag("expense")
                Text("收入").tag("income")
            }
            .pickerStyle(.segmented)
            .onChange(of: type) { _ in category = categories.first ?? "" }

            Text(amountText.isEmpty ? "¥0" : "¥" + amountText)
                .font(.system(size: 52, weight: .bold, design: .rounded))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72),
                                         spacing: 8)], spacing: 8) {
                ForEach(categories, id: \.self) { name in
                    Button(name) { category = name }
                        .font(.subheadline.weight(.medium))
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity)
                        .background(category == name
                                    ? YangTheme.accent.opacity(0.35)
                                    : YangTheme.cardFill,
                                    in: Capsule())
                        .foregroundStyle(YangTheme.text)
                }
            }

            TextField("备注（可选）", text: $note)
                .textFieldStyle(.roundedBorder)

            keypad

            Button {
                guard let amount = Double(amountText), amount > 0
                else { return }
                Task {
                    await store.add(
                        type: type, amount: amount,
                        category: category.isEmpty
                            ? (categories.first ?? "其他") : category,
                        note: note)
                    onDone()
                }
            } label: {
                Text("保存")
                    .font(.headline).foregroundStyle(YangTheme.onAccent)
                    .frame(maxWidth: .infinity).padding(.vertical, 15)
                    .background(Double(amountText) ?? 0 > 0
                                ? YangTheme.accent : YangTheme.secondary.opacity(0.4),
                                in: Capsule())
            }
            .disabled(!(Double(amountText) ?? 0 > 0))
        }
        .padding(20)
        .onAppear { type = initialType; category = categories.first ?? "" }
        .presentationDetents([.large])
    }

    private var keypad: some View {
        let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9",
                    ".", "0", "⌫"]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(),
                                                            spacing: 8),
                                        count: 3), spacing: 8) {
            ForEach(keys, id: \.self) { key in
                Button { tap(key) } label: {
                    Text(key)
                        .font(.system(size: 26, weight: .medium,
                                      design: .rounded))
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(YangTheme.cardFill,
                                    in: RoundedRectangle(cornerRadius: 16))
                        .foregroundStyle(YangTheme.text)
                }
            }
        }
    }

    private func tap(_ key: String) {
        switch key {
        case "⌫" :
            if !amountText.isEmpty { amountText.removeLast() }
        case "." :
            if !amountText.contains(".") {
                amountText += amountText.isEmpty ? "0." : "."
            }
        default:
            if let dot = amountText.firstIndex(of: "."),
               amountText.distance(from: dot, to: amountText.endIndex) > 2 {
                return
            }
            if amountText == "0" { amountText = key }
            else if amountText.count < 10 { amountText += key }
        }
    }
}

// MARK: - Categories

struct CategoryManageView: View {
    @ObservedObject var store: LedgerStore
    var onDone: () -> Void
    @State private var expense: [String] = []
    @State private var income: [String] = []
    @State private var newExpense = ""
    @State private var newIncome = ""

    var body: some View {
        NavigationStack {
            List {
                Section("支出分类") {
                    ForEach(expense, id: \.self) { Text($0) }
                        .onDelete { expense.remove(atOffsets: $0) }
                    HStack {
                        TextField("新分类", text: $newExpense)
                        Button("添加") {
                            add(&newExpense, to: &expense)
                        }
                    }
                }
                Section("收入分类") {
                    ForEach(income, id: \.self) { Text($0) }
                        .onDelete { income.remove(atOffsets: $0) }
                    HStack {
                        TextField("新分类", text: $newIncome)
                        Button("添加") { add(&newIncome, to: &income) }
                    }
                }
            }
            .navigationTitle("分类管理")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        Task {
                            await store.saveCategories(expense: expense,
                                                       income: income)
                            onDone()
                        }
                    }
                }
            }
            .onAppear {
                expense = store.data.expenseCategories
                income = store.data.incomeCategories
            }
        }
    }

    private func add(_ text: inout String, to list: inout [String]) {
        let name = text.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, !list.contains(name) { list.append(name) }
        text = ""
    }
}
