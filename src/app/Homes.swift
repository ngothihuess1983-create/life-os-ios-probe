import SwiftUI
import PhotosUI

struct StatusHome: View {
    @EnvironmentObject private var model: LifeModel
    @State private var date = Date()
    @State private var fact: Fact = .sleep
    private let choices: [Fact] = [.sleep, .activity, .mood, .smoke, .screen]

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                DateRuler(date: $date)
                HStack(spacing: 0) {
                    ForEach(choices) { item in
                        Button {
                            fact = item
                        } label: {
                            Image(systemName: item.icon)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(item == fact ? Ink.seal.opacity(0.15) : .clear, in: Capsule())
                                .foregroundStyle(item == fact ? Ink.seal : Color.primary)
                        }
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(item == fact ? .isSelected : [])
                    }
                }.padding(4).lens()
                NavigationLink {
                    Detail(fact: fact, date: date)
                } label: {
                    TicketFace(title: fact.title, icon: fact.icon,
                               value: fact.display(model.journal.value(fact, day: Day.key(date))),
                               foot: "明细与趋势", tint: Ink.blue)
                }.buttonStyle(.plain)
                Button {
                    model.editor = EditorRoute(fact: fact, date: date)
                } label: {
                    Label("记录\(fact.title)", systemImage: "plus").padding(.horizontal, 12)
                }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                if fact == .screen { ScreenshotButton(fact: .screen, date: date) }
            }
            .frame(maxWidth: 460).padding(.horizontal, 26).padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .background(Desk())
        .navigationTitle("状态")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { SettingsPage(hub: model.hub) } label: {
                    Image(systemName: "gearshape").accessibilityLabel("设置")
                }
            }
        }
        .onChange(of: model.today) { old, _ in if Day.key(date) == old { date = Date() } }
    }
}

struct LedgerHome: View {
    @EnvironmentObject private var model: LifeModel
    @State private var date = Date()
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var fanned = false

    var body: some View {
        ScrollView {
            VStack(spacing: 30) {
                DateRuler(date: $date)
                NavigationLink {
                    Detail(fact: .expense, date: date)
                } label: {
                    ZStack {
                        TicketStock(tint: Ink.blue)
                            .rotationEffect(.degrees(fanned ? -12 : 0), anchor: .bottom)
                            .offset(x: fanned ? -20 : 0, y: 7)
                        TicketStock(tint: Ink.leaf)
                            .rotationEffect(.degrees(fanned ? 12 : 0), anchor: .bottom)
                            .offset(x: fanned ? 20 : 0, y: 7)
                        TicketFace(title: "当日支出", icon: "yensign",
                                   value: Fact.expense.display(model.journal.value(.expense, day: Day.key(date))),
                                   foot: "查看账单", tint: Ink.peach)
                            .overlay(alignment: .topTrailing) {
                                Text("支出").font(.caption2.bold()).tracking(1)
                                    .padding(5).overlay(RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1.3))
                                    .foregroundStyle(Ink.seal).rotationEffect(.degrees(11)).padding(17)
                                    .accessibilityHidden(true)
                            }
                    }
                    .frame(height: 256).padding(.horizontal, 46).padding(.vertical, 28)
                }
                .buttonStyle(.plain)
                .onAppear { withAnimation(reduce ? nil : .spring(duration: 0.48, bounce: 0.18)) { fanned = true } }
                Button { model.editor = EditorRoute(fact: .expense, date: date) } label: {
                    Label("记一笔", systemImage: "plus").padding(.horizontal, 18)
                }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                ScreenshotButton(fact: .expense, date: date)
            }
            .frame(maxWidth: 460).padding(.horizontal, 20).padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .background(Desk()).navigationTitle("记账")
        .onChange(of: model.today) { old, _ in if Day.key(date) == old { date = Date() } }
    }
}

struct ScreenshotButton: View {
    let fact: Fact
    let date: Date
    @EnvironmentObject private var model: LifeModel
    @State private var item: PhotosPickerItem?
    @State private var busy = false

    var body: some View {
        let isBusy = busy
        PhotosPicker(selection: $item, matching: .images, preferredItemEncoding: .current) {
            Label(isBusy ? "正在识别…" : "读取截图", systemImage: "text.viewfinder")
                .padding(.horizontal, 19).frame(height: 44)
        }
        .lens()
        .disabled(busy)
        .onChange(of: item) { _, selected in
            guard let selected else { return }
            busy = true
            Task {
                defer { busy = false; item = nil }
                do {
                    guard let data = try await selected.loadTransferable(type: Data.self) else {
                        throw JournalError.invalid
                    }
                    model.notice = try await Capture.run(data, fact: fact, date: date)
                    model.reload(sync: true)
                } catch { model.notice = error.localizedDescription }
            }
        }
    }
}

struct ArchiveHome: View {
    @EnvironmentObject private var model: LifeModel
    @State private var date = Date()

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                PoolCalendar(date: $date)
                NavigationLink {
                    Detail(fact: nil, date: date)
                } label: {
                    HStack {
                        Text(Day.key(date)).monospacedDigit()
                        Spacer()
                        Label("当天记录", systemImage: "arrow.up.right")
                    }.padding(.horizontal, 18).frame(minHeight: 52).lens()
                }.buttonStyle(.plain)
                NavigationLink {
                    LibraryPage()
                } label: {
                    HStack {
                        Label("档案与历史", systemImage: "books.vertical")
                        Spacer()
                        let n = model.journal.drafts.count + model.journal.conflicts.count
                        if n > 0 { Text("\(n) 待核对").font(.caption) }
                        Image(systemName: "chevron.right")
                    }.padding(.horizontal, 14).frame(minHeight: 44)
                }
            }
            .padding(20).frame(maxWidth: 480).frame(maxWidth: .infinity)
        }
        .background(Desk()).navigationTitle("存档")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach([Fact.life, .milestone, .profile]) { fact in
                        Button(fact.title, systemImage: fact.icon) {
                            model.editor = EditorRoute(fact: fact, date: date)
                        }
                    }
                } label: { Image(systemName: "plus").accessibilityLabel("新增档案") }
            }
        }
        .onChange(of: model.today) { old, _ in if Day.key(date) == old { date = Date() } }
    }
}
