import AppKit
import SwiftUI
import ApplicationServices
import CoreGraphics
import AVFoundation
import Speech

@MainActor
func runMain() {
    Bench.markProcessStart()
    let arguments = CommandLine.arguments

    if arguments.contains("--permcheck") {
        print("AX trusted:", AXIsProcessTrusted(), "post:", CGPreflightPostEventAccess(), "screen:", CGPreflightScreenCaptureAccess(), "mic:", AVCaptureDevice.authorizationStatus(for: .audio).rawValue, "speech:", SFSpeechRecognizer.authorizationStatus().rawValue)
        exit(0)
    }

    if arguments.contains("--selftest") {
        var mock: String?
        if let i = arguments.firstIndex(of: "--mock"), i + 1 < arguments.count {
            mock = arguments[i + 1]
        }
        let code = SelfTest.run(mockURL: mock)
        exit(code)
    }

    if arguments.contains("--bench") {
        var mock: String?
        if let i = arguments.firstIndex(of: "--mock"), i + 1 < arguments.count {
            mock = arguments[i + 1]
        }
        var rounds = 3
        if let i = arguments.firstIndex(of: "--rounds"), i + 1 < arguments.count,
           let n = Int(arguments[i + 1]) {
            rounds = n
        }
        exit(Bench.run(mockURL: mock, rounds: rounds))
    }

    if arguments.contains("--mousecheck") {
        exit(MouseCheck.run())
    }

    if arguments.contains("--voicecheck") {
        var mock: String?
        if let i = arguments.firstIndex(of: "--mock"), i + 1 < arguments.count {
            mock = arguments[i + 1]
        }
        Loc.apply(.zh)
        exit(VoiceCheck.run(mock: mock))
    }

    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}

MainActor.assumeIsolated {
    runMain()
}
