import Foundation
import Testing
@testable import ProcessesCore

@Suite struct TerminalJobTests {
    @Test(arguments: [
        ("/usr/bin/rsync", ["rsync", "-a", "/Volumes/Backup/", "."], "rsync"),
        ("/opt/tools/bin/ffmpeg", ["ffmpeg", "-i", "film.mov", "film.mp4"], "ffmpeg"),
        ("/usr/bin/make", ["make", "test"], "make test"),
        // Two words at most, and only plain ones.
        ("/usr/bin/git", ["git", "clone", "https://example.com/lantern.git"], "git clone"),
        ("/usr/bin/tool", ["tool", "one", "two", "three"], "tool one two"),
        // Whatever only carries out a script is called by the script.
        ("/bin/bash", ["bash", "/opt/tools/backup.sh", "nightly"], "backup.sh nightly"),
        ("/usr/bin/python3", ["python3", "train.py", "--epochs", "4"], "train.py"),
        ("/opt/tools/Python.app/Contents/MacOS/Python", ["/opt/tools/Python.app/Contents/MacOS/Python", "train.py"], "train.py"),
        ("/opt/tools/bin/node", ["node", "/opt/tools/bin/npm", "run", "test"], "npm run test"),
        ("/bin/zsh", ["zsh", "-c", "sleep 5"], "zsh"),
        ("/usr/bin/python3", ["python3", "-m", "http.server"], "python3"),
        // A program that has given itself a title leaves its other words empty.
        ("/opt/tools/bin/node", ["npm run build", "", "", ""], "npm run build"),
        // The name somebody typed, and not the version its link leads to.
        ("/opt/tools/share/lantern/versions/2.1.3", ["lantern", ""], "lantern"),
        // Nothing to read is no reason to hide it.
        ("/usr/bin/rsync", [], "rsync"),
    ] as [(String, [String], String)])
    func aCommandIsCalledByWhatWasTyped(path: String, words: [String], name: String) {
        #expect(TerminalJob.name(path, words: words) == name)
    }

    @Test(arguments: [
        ("/bin/zsh", ["-zsh"]), ("/bin/zsh", ["zsh", "-i"]), ("/opt/tools/bin/fish", ["-fish"]), ("/bin/bash", ["bash"]),
        ("/usr/bin/login", ["login", "-pf", "ada"]), ("/opt/tools/bin/tmux", ["tmux", "attach"]), ("/usr/bin/screen", ["screen"]),
        ("/usr/bin/python3", ["python3"]), ("/opt/tools/bin/node", ["node"]),
    ] as [(String, [String])])
    func whatWaitsForSomebodyToTypeIsNoCommand(path: String, words: [String]) {
        #expect(TerminalJob.name(path, words: words) == nil)
    }

    /// Lays out a command line the way the kernel hands it over.
    private func block(count: Int32, path: String, words: [String], behind: [String]) -> ArraySlice<UInt8> {
        let head = withUnsafeBytes(of: count.littleEndian) { Array($0) }
        let text = Array(path.utf8) + [0, 0, 0, 0] + (words + behind).flatMap { Array($0.utf8) + [0] }
        return (head + text)[...]
    }

    @Test func onlyTheWordsAreReadAndNeverTheEnvironmentBehindThem() {
        let secret = ["TOKEN=do-not-read-me", "HOME=/Users/ada"]
        #expect(TerminalJob.words(in: block(count: 3, path: "/usr/bin/make", words: ["make", "-j", "test"], behind: secret)) == ["make", "-j", "test"])
        // Words a program has emptied are still words, so that nothing behind them moves up.
        #expect(TerminalJob.words(in: block(count: 3, path: "/usr/bin/node", words: ["npm run build", "", ""], behind: secret)) == ["npm run build", "", ""])
        // A number that cannot be, and too little to read a number from.
        #expect(TerminalJob.words(in: block(count: 0, path: "/usr/bin/make", words: ["make"], behind: secret)).isEmpty)
        #expect(TerminalJob.words(in: block(count: -1, path: "/usr/bin/make", words: ["make"], behind: secret)).isEmpty)
        #expect(TerminalJob.words(in: [3, 0]).isEmpty && TerminalJob.words(in: []).isEmpty)
    }

    @Test func theKernelTellsTheWordsOfAProcessOfThisUser() {
        // The one process whose command line is known here is this one.
        #expect(TerminalJob.words(of: getpid()) == CommandLine.arguments)
        #expect(TerminalJob.words(of: 0).isEmpty)
        let jobs = TerminalJob.running()
        #expect(jobs.allSatisfy { !$0.name.isEmpty && $0.started < Date() })
        #expect(jobs.map(\.started) == jobs.map(\.started).sorted(by: >))
    }
}
