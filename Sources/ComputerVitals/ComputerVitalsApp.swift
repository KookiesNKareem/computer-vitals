import SwiftUI
import VitalsUI

/// The application entry point.
///
/// Deliberately the whole of the executable target: everything else lives in `VitalsUI`
/// and `VitalsCore`, which are libraries and therefore testable. This file exists only to
/// declare `@main`.
///
/// The file is not named `main.swift` on purpose - SwiftPM treats that name as top-level
/// script code, which is incompatible with the `@main` attribute an App requires.
@main
struct ComputerVitalsApp: App {
    var body: some Scene {
        VitalsScenes()
    }
}
