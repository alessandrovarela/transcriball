import SwiftUI
import AVFoundation
import Darwin

@main
struct TestRunner {
    @MainActor static func main() {
        signal(SIGPIPE, SIG_IGN)
        if let i = CommandLine.arguments.firstIndex(of: "--native-suppression-process"), CommandLine.arguments.count == i + 3 {
            do {
                try NativeMeetSuppressionValidation.process(root: URL(fileURLWithPath: CommandLine.arguments[i+1]), stage: CommandLine.arguments[i+2])
                return
            } catch { print(error); exit(1) }
        }
        if CommandLine.arguments.contains("--native-suppression-test") {
            do { try NativeMeetSuppressionValidation.run(); return }
            catch { print(error); exit(1) }
        }
        if CommandLine.arguments.contains("--native-resilience-test") {
            do { try NativeResilienceValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--hidden-integration-test") {
            do { try NativeHiddenIntegrationValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--hidden-ax-test") {
            do { try NativeHiddenMeetValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--capture-recovery-test") {
            Task {
                do { try await CaptureRecoveryValidation.run(); exit(0) }
                catch { fputs("\(error)\n", stderr); exit(1) }
            }
            RunLoop.main.run(); return
        }
        if CommandLine.arguments.contains("--capture-lifecycle-test") {
            Task {
                do { try await CaptureDevicesValidation.run(); exit(0) }
                catch { fputs("\(error)\n", stderr); exit(1) }
            }
            RunLoop.main.run(); return
        }
        if CommandLine.arguments.contains("--native-visual-test") {
            do { try NativeMeetAccessibilityValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--capture-startup-test") {
            do { try ManualValidation.startupTest(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--native-continuity-test") {
            do { try NativeMeetContinuityValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--native-start-test") {
            do { try NativeMeetStartValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--native-stop-test") {
            do { try NativeMeetStopValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--microphone-permission-test") {
            do { try MicrophonePermissionValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--native-visual-sample") {
            Task {
                let reader = NativeMeetAccessibility()
                let first = reader.sample()
                do {
                    if first.requestedChromeAccessibility { try await Task.sleep(nanoseconds: 3_200_000_000) }
                    let sample = first.requestedChromeAccessibility ? reader.sample() : first
                    print(String(decoding: try JSONEncoder().encode(sample), as: UTF8.self)); exit(0)
                } catch { fputs("\(error)\n", stderr); exit(1) }
            }
            RunLoop.main.run(); return
        }
        if CommandLine.arguments.contains("--native-observer-test") {
            do { try NativeObserverValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--native-observer-sample") {
            let raw = NativeAudioSampler.sample()
            let value = NativeMeetingHypothesis.signals(raw, ownPID: getpid())
            do {
                let data = try JSONEncoder().encode(value)
                print("{\"complete\":\(raw.complete),\"errors\":\(raw.errors),\"signals\":\(String(decoding: data, as: UTF8.self))}")
                return
            } catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--meet-test") {
            do { try MeetValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--retention-test") {
            do { try RetentionValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--library-test") {
            do { try LibraryValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--update-test") {
            do { try UpdateValidation.run(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--hour-boundary-test") {
            do { try ManualValidation.hourBoundary(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.contains("--self-test") {
            do { try ManualValidation.selfTest(); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--manual-replay"), CommandLine.arguments.count > i+1,
           let j = CommandLine.arguments.firstIndex(of: "--output"), CommandLine.arguments.count > j+1 {
            do {
                if CommandLine.arguments.contains("--library-root") { try SessionStore.prepare(migrate: false) }
                try ManualValidation.replay(URL(fileURLWithPath: CommandLine.arguments[i+1]),
                                            output: URL(fileURLWithPath: CommandLine.arguments[j+1])); return }
            catch { fputs("\(error)\n", stderr); exit(1) }
        }
        fputs("Missing or unsupported test option\n", stderr); exit(2)
    }
}
