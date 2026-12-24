import SwiftUI
import ScanCore

@main
struct Scanner3DApp: App {
    @StateObject private var library: Library
    @State private var path: [Route] = []

    init() {
        #if targetEnvironment(simulator)
        let l = Demo.library()
        #else
        let l = Library()
        #endif
        _library = StateObject(wrappedValue: l)
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $path) {
                HomeScreen(path: $path)
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .pick: PickScreen(path: $path)
                        case .purpose(let s): PurposeScreen(subject: s, path: $path)
                        case .prepare(let s, let p): PrepareScreen(subject: s, purpose: p, path: $path)
                        case .model(let s): ModelScreen(scan: s, path: $path)
                        }
                    }
            }
            .tint(.ink)
            .preferredColorScheme(.light)
            .environmentObject(library)
            #if targetEnvironment(simulator)
            .task { path = Demo.path(library) }
            #endif
        }
    }
}

enum Route: Hashable {
    case pick, purpose(Subject), prepare(Subject, Purpose), model(Scan)
}
