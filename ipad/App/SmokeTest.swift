// SPDX-License-Identifier: GPL-3.0-or-later
// CI's check that the app runs: the simulator build, launched with
// SWIFTIFY_SMOKE=1, drives the real core and prints what happened. Device
// builds do not contain it.
#if targetEnvironment(simulator)
import AVFoundation
import Foundation

@MainActor
enum SmokeTest {
    static var wanted: Bool { ProcessInfo.processInfo.environment["SWIFTIFY_SMOKE"] == "1" }

    static func run(_ model: AppModel) async {
        func say(_ line: String) {
            print("SMOKE " + line)
            fflush(stdout)
        }
        await playAFile(model, say)
        do {
            let secrets = KeychainSecrets()
            try secrets.write(Data("smoke".utf8))
            let same = try secrets.read() == Data("smoke".utf8)
            try secrets.delete()
            say("keychain matches=\(same)")
        } catch {
            // an ad-hoc signed simulator app may be given no Keychain
            say("keychain unavailable")
        }
        // the network is the runner's: reported, not required
        await model.loadHome()
        say("home shelves=\(model.home.value?.shelves.count ?? -1)")
        model.search("千本桜")
        await model.waitForSearch()
        let found = model.searchState.value?.tracks.filter { !$0.isLocalFile } ?? []
        say("search songs=\(found.count)")
        if let song = found.first {
            model.player.play([song])
            await model.player.waitForLoad()
            try? await Task.sleep(for: .seconds(3))
            say("stream state=\(model.player.state) position=\(model.player.positionMs) "
                + "problem=\(String(describing: model.player.problem))")
            await model.waitForLyrics()
            say("lyrics lines=\(model.lyrics?.lyrics.lines.count ?? 0)")
            model.player.pause()
        }
        say("done")
        exit(0)
    }

    private static func playAFile(_ model: AppModel, _ say: (String) -> Void) async {
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("smoke.wav")
            try tone(seconds: 20).write(to: url)
            let track = try model.library.bringIn(url)
            defer { model.deleteImport(track.id) }
            model.player.play([track])
            await model.player.waitForLoad()
            try await Task.sleep(for: .seconds(3))
            let first = model.player.positionMs
            model.player.seek(ms: 10_000)
            try await Task.sleep(for: .seconds(2))
            let second = model.player.positionMs
            say("session category=\(AVAudioSession.sharedInstance().category.rawValue)")
            let good = model.player.state == .playing && first > 1000 && second > 10_500
            var verdict = "FAIL file"
            if good { verdict = "file ok" }
            say("\(verdict) state=\(model.player.state) position=\(first),\(second) "
                + "problem=\(String(describing: model.player.problem))")
        } catch {
            say("FAIL file \(error)")
        }
    }

    private static func tone(seconds: Int) -> Data {
        let rate = 44_100
        var data = Data("RIFF".utf8)
        func add<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let size = seconds * rate * 2
        add(UInt32(36 + size))
        data.append(Data("WAVEfmt ".utf8))
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate * 2))
        add(UInt16(2)); add(UInt16(16))
        data.append(Data("data".utf8))
        add(UInt32(size))
        for i in 0 ..< seconds * rate { add(Int16(2000 * sin(Double(i) * 0.06))) }
        return data
    }
}
#endif
