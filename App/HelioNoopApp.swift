import SwiftUI

@main
struct HelioNoopApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(Theme.blue)
                .task { await model.launch() }
                .onChange(of: scenePhase) { if scenePhase == .active { model.becameActive() } }
        }
    }
}

struct RootView: View {
    enum Tab: String { case today, sleep, effort, trends, more }

    @Environment(AppModel.self) private var model
    // `-tab sleep` as a launch argument opens the app there.
    @State private var tab = UserDefaults.standard.string(forKey: "tab").flatMap(Tab.init) ?? .today

    var body: some View {
        @Bindable var model = model
        Group {
            if model.mode == .new {
                WelcomeView()
            } else {
                TabView(selection: $tab) {
                    TodayView().tabItem { Label("Today", systemImage: "circle.dashed.inset.filled") }.tag(Tab.today)
                    SleepView().tabItem { Label("Rest", systemImage: "moon.fill") }.tag(Tab.sleep)
                    EffortView().tabItem { Label("Effort", systemImage: "flame.fill") }.tag(Tab.effort)
                    TrendsView().tabItem { Label("Trends", systemImage: "chart.xyaxis.line") }.tag(Tab.trends)
                    MoreView().tabItem { Label("More", systemImage: "ellipsis") }.tag(Tab.more)
                }
            }
        }
        .alert("Something went wrong", isPresented: $model.hasProblem) {} message: { Text(model.problem ?? "") }
    }
}
