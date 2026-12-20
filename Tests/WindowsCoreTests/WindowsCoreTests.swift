import CoreGraphics
import Foundation
import Testing
@testable import WindowsCore

private let wide = Desk(identity: DeskIdentity(vendor: 1, model: 34, serial: 7), name: "Wide", frame: CGRect(x: 0, y: 0, width: 3440, height: 1440),
                        visible: CGRect(x: 0, y: 25, width: 3440, height: 1415), isMain: true)
private let lid = Desk(identity: DeskIdentity(vendor: 2, model: 14, serial: 0), name: "Lid", frame: CGRect(x: 3440, y: 458, width: 1512, height: 982),
                       visible: CGRect(x: 3440, y: 496, width: 1512, height: 944))
private let home = Setup([lid, wide])

private func window(_ ticket: Int, _ app: String, _ title: String, _ frame: CGRect, isMinimized: Bool = false) -> OpenWindow {
    OpenWindow(ticket: ticket, app: app, appName: app.capitalized, title: title, frame: frame, isMinimized: isMinimized)
}

struct TileTests {
    @Test func aPlaceIsAShareOfWhatWindowsMayUse() {
        let any = CGRect(x: 100, y: 100, width: 800, height: 600)
        #expect(Tile.leftHalf.frame(in: wide.visible, window: any) == CGRect(x: 0, y: 25, width: 1720, height: 1415))
        #expect(Tile.rightHalf.frame(in: wide.visible, window: any) == CGRect(x: 1720, y: 25, width: 1720, height: 1415))
        #expect(Tile.bottomRight.frame(in: wide.visible, window: any) == CGRect(x: 1720, y: 733, width: 1720, height: 707))
        #expect(Tile.maximize.frame(in: wide.visible, window: any) == wide.visible)
        // Thirds of a width that does not divide by three still meet without a gap or an overlap.
        let thirds = [Tile.firstThird, .centerThird, .lastThird].map { $0.frame(in: wide.visible, window: any) }
        #expect(thirds.map(\.minX) == [0, 1147, 2293] && thirds.map(\.maxX) == [1147, 2293, 3440])
        #expect(Tile.firstTwoThirds.frame(in: wide.visible, window: any).maxX == 2293 && Tile.lastTwoThirds.frame(in: wide.visible, window: any).minX == 1147)
        // The centre keeps the size of the window, cut down to what the display has room for.
        #expect(Tile.center.frame(in: wide.visible, window: any) == CGRect(x: 1320, y: 433, width: 800, height: 600))
        #expect(Tile.center.frame(in: lid.visible, window: CGRect(x: 0, y: 0, width: 4000, height: 500)) == CGRect(x: 3440, y: 718, width: 1512, height: 500))
        // On a display that stands upright, thirds are rows.
        let upright = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        #expect(Tile.firstThird.frame(in: upright, window: any) == CGRect(x: 0, y: 0, width: 1080, height: 640))
        #expect(Tile.lastTwoThirds.frame(in: upright, window: any) == CGRect(x: 0, y: 640, width: 1080, height: 1280))
        #expect(Set(Tile.allCases.map(\.title)).count == Tile.allCases.count)
    }

    @Test func theSameKeyAgainTurnsAHalfIntoTwoThirdsAndThenAThird() {
        var frame = CGRect(x: 400, y: 300, width: 900, height: 700)
        var widths: [CGFloat] = []
        for _ in 0..<4 {
            frame = Tile.leftHalf.next(in: wide.visible, window: frame)
            widths.append(frame.width)
        }
        #expect(widths == [1720, 2293, 1147, 1720] && frame.minX == 0)
        // An app that rounds to its own grid still counts as being there.
        let nearly = CGRect(x: 1722, y: 25, width: 1716, height: 1409)
        #expect(Tile.rightHalf.next(in: wide.visible, window: nearly) == Tile.lastTwoThirds.frame(in: wide.visible, window: nearly))
        // Other places have no round, and on an upright display the halves have none either.
        #expect(Tile.maximize.next(in: wide.visible, window: wide.visible) == wide.visible)
        let upright = CGRect(x: 0, y: 0, width: 1080, height: 1920), half = Tile.leftHalf.frame(in: upright, window: frame)
        #expect(Tile.leftHalf.next(in: upright, window: half) == half)
    }
}

struct SetupTests {
    @Test func aSetupTellsOneDeskFromAnother() {
        #expect(home.desks.map(\.name) == ["Wide", "Lid"], "the main display first")
        #expect(home.title == "Wide + Lid" && Setup([]).title == "No display" && Setup([]).key.isEmpty)
        #expect(home.key == "1-34-7@3440x1440+0+0|2-14-0@1512x982+3440+458")
        // The same displays standing differently are another desk, and so is one of them alone.
        let moved = Desk(identity: lid.identity, name: "Lid", frame: CGRect(x: -1512, y: 0, width: 1512, height: 982))
        #expect(Setup([wide, moved]).key != home.key && Setup([wide]).key != home.key)
        #expect(Setup([wide, moved]).desks.map(\.name) == ["Wide", "Lid"])
    }

    @Test func aWindowIsOnTheDisplayThatHoldsMostOfIt() {
        #expect(home.desk(for: CGRect(x: 3000, y: 600, width: 800, height: 600))?.name == "Wide")
        #expect(home.desk(for: CGRect(x: 3200, y: 600, width: 800, height: 600))?.name == "Lid")
        // One that hangs in the void belongs to the nearest.
        #expect(home.desk(for: CGRect(x: 6000, y: 200, width: 400, height: 300))?.name == "Lid" && Setup([]).desk(for: .zero) == nil)
        #expect(home.desk(after: wide, step: 1) == lid && home.desk(after: lid, step: 1) == wide && home.desk(after: wide, step: -1) == lid)
        #expect(Setup([wide]).desk(after: wide, step: 1) == nil)
        // The same share of the other display.
        let hopped = Arranger.hop(Tile.rightHalf.frame(in: wide.visible, window: .zero), from: wide, to: lid)
        #expect(hopped == CGRect(x: 4196, y: 496, width: 756, height: 944))
    }
}

struct ArrangerTests {
    private let open = [
        window(1, "safari", "Release notes", CGRect(x: 0, y: 25, width: 1147, height: 1415)),
        window(2, "terminal", "build", CGRect(x: 1147, y: 25, width: 1146, height: 707)),
        window(3, "calendar", "Week", CGRect(x: 3440, y: 496, width: 1512, height: 944)),
        window(4, "music", "Listen Now", CGRect(x: 3700, y: 640, width: 900, height: 620), isMinimized: true),
    ]

    @Test func aProfileLeadsEveryWindowBackToThePointOnTheDeskItWasSavedOn() {
        let placements = Arranger.capture(open, in: home)
        #expect(placements.map(\.deskIndex) == [0, 0, 1, 1] && placements.map(\.app) == ["safari", "terminal", "calendar", "music"])
        #expect(placements[1].frame == CGRect(x: 1147, y: 0, width: 1146, height: 707) && placements[3].isMinimized)
        #expect(placements.map { Arranger.frame(for: $0, in: home) } == open.map(\.frame))
        // With the lid display on the other side the windows go with their display.
        let moved = Setup([wide, Desk(identity: lid.identity, name: "Lid", frame: CGRect(x: -1512, y: 0, width: 1512, height: 982), visible: CGRect(x: -1512, y: 38, width: 1512, height: 944))])
        #expect(Arranger.frame(for: placements[2], in: moved) == CGRect(x: -1512, y: 38, width: 1512, height: 944))
        #expect(Arranger.frame(for: placements[0], in: Setup([])) == nil)
    }

    @Test func onAnotherDeskAWindowTakesTheSameShare() {
        let placements = Arranger.capture(open, in: home)
        // The office has one display of another make: everything lands on it, by proportion.
        let office = Setup([Desk(identity: DeskIdentity(vendor: 3, model: 27, serial: 1), name: "Office", frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                 visible: CGRect(x: 0, y: 25, width: 2560, height: 1415), isMain: true)])
        #expect(Arranger.frame(for: placements[0], in: office) == CGRect(x: 0, y: 25, width: 854, height: 1415))
        #expect(Arranger.frame(for: placements[2], in: office) == CGRect(x: 0, y: 25, width: 2560, height: 1415), "the second display is gone: the main one takes it")
        // The same display at a lower resolution: by share as well, so that nothing hangs off its edge.
        let scaled = Setup([Desk(identity: wide.identity, name: "Wide", frame: CGRect(x: 0, y: 0, width: 2580, height: 1080), visible: CGRect(x: 0, y: 25, width: 2580, height: 1055), isMain: true)])
        #expect(Arranger.frame(for: placements[1], in: scaled) == CGRect(x: 860, y: 25, width: 860, height: 527))
        // Two displays of one make without serial numbers: the place in the setup tells them apart.
        let twin = DeskIdentity(vendor: 9, model: 9, serial: 0)
        let twins = Setup([Desk(identity: twin, name: "Left", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true),
                           Desk(identity: twin, name: "Right", frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080))])
        let onRight = Arranger.capture([window(1, "notes", "", CGRect(x: 2000, y: 100, width: 600, height: 400))], in: twins)
        #expect(onRight[0].deskIndex == 1 && Arranger.frame(for: onRight[0], in: twins) == CGRect(x: 2000, y: 100, width: 600, height: 400))
    }

    @Test func windowsAreFoundAgainByWhatTheyAreCalled() {
        let placements = Arranger.capture([window(1, "notes", "Ideas", .init(x: 0, y: 25, width: 500, height: 500)), window(2, "notes", "report.txt — Edited", .init(x: 500, y: 25, width: 500, height: 500)),
                                           window(3, "notes", "Untitled", .init(x: 1000, y: 25, width: 500, height: 500))], in: home)
        let now = [window(7, "notes", "Something new", .zero), window(8, "notes", "report.txt", .zero), window(9, "notes", "Ideas", .zero)]
        // The same title first, then the same beginning, then what is left.
        #expect(Arranger.match(placements, to: now) == [2, 1, 0])
        // Fewer windows than places: the ones called alike are served, the rest goes without.
        #expect(Arranger.match(placements, to: [now[1]]) == [nil, 0, nil] && Arranger.match(placements, to: []) == [nil, nil, nil])
        #expect(Arranger.match([], to: now).isEmpty)
        #expect(Arranger.stem("report.txt — Edited") == "report.txt" && Arranger.stem("Inbox - 3 messages") == "Inbox" && Arranger.stem("well-known") == "well-known")
        #expect(Arranger.apps(of: placements + Arranger.capture([window(4, "mail", "Inbox", .init(x: 0, y: 25, width: 10, height: 10))], in: home)).map(\.name) == ["Notes", "Mail"])
    }

    @Test func aProfileHoldsOnePicturePerDeskAndSurvivesBeingWritten() throws {
        let early = Date(timeIntervalSince1970: 1_000), late = Date(timeIntervalSince1970: 2_000)
        var profile = Profile(name: "Work", variants: [home.key: .init(setup: home.title, placements: Arranger.capture(open, in: home), savedAt: early)])
        #expect(profile.variant(for: home)?.isExact == true && profile.variant(for: Setup([wide]))?.isExact == false)
        // On a desk it was never saved on, the latest picture counts.
        profile.variants["elsewhere"] = .init(setup: "Elsewhere", placements: [], savedAt: late)
        #expect(profile.variant(for: Setup([wide]))?.variant.setup == "Elsewhere" && Profile(name: "Empty").variant(for: home) == nil)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(Profile.self, from: encoder.encode(profile)) == profile)
    }
}
