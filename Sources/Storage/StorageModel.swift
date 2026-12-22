import Foundation
import ModuleKit
import Observation
import StorageCore

/// Storage as a whole: three pages that look at one disk. A scan finds what can go, a map shows
/// where the room went, and an app goes together with what it left behind. What one page takes
/// away, the others show as gone.
@MainActor
@Observable
public final class StorageModel {
    enum Area: String, CaseIterable {
        case clean, space, apps

        var title: String { rawValue.capitalized }
    }

    var area = Area.clean
    @ObservationIgnored let ground: Ground
    @ObservationIgnored let bin: Bin
    @ObservationIgnored let sweep: Sweep
    @ObservationIgnored let atlas: Atlas
    @ObservationIgnored let uninstaller: Uninstaller

    public convenience init(context: ModuleContext) {
        self.init(context: context, world: World())
    }

    init(context: ModuleContext, world: World) {
        ground = Ground(context: context, world: world)
        bin = Bin(ground: ground)
        sweep = Sweep(ground: ground, bin: bin)
        atlas = Atlas(ground: ground, bin: bin)
        uninstaller = Uninstaller(ground: ground, bin: bin)
        ground.onApps = { [sweep] in sweep.review() }
        // A scan goes through the home folder anyway: the map of it comes for free.
        sweep.onMapped = { [atlas] in if !atlas.isLooking { atlas.show($0) } }
        bin.onLeft = { [sweep, atlas, uninstaller] errand, thrown in
            sweep.left(errand, thrown)
            atlas.left(errand, thrown)
            uninstaller.left(errand, thrown)
        }
        bin.onBack = { [sweep, atlas, uninstaller] thrown in
            sweep.back(thrown)
            atlas.back(thrown)
            uninstaller.back(thrown)
        }
    }

    public func start() {}

    /// Nothing runs by itself: a scan or a look is taken when the user asks for one. Coming on
    /// screen only reads how full the disk is, which apps are open and whether macOS lets it look.
    public func attention(_ isOnScreen: Bool) {
        ground.attend(isOnScreen)
        guard isOnScreen else { return sweep.disarm() }
        if ground.canLook(), area == .apps { uninstaller.list() }
    }

    /// "clean", "space" and "apps" lead to the pages, the name of a shelf to what a scan found
    /// for it, and "apps/" with the path of an app to that app.
    public func visit(_ place: String) {
        let way = place.split(separator: "/", maxSplits: 1).map(String.init)
        guard let first = way.first else { return }
        if let area = Area(rawValue: first) {
            scope = area.rawValue
            if area == .clean { sweep.close() }
            if area == .apps, way.count == 2 { uninstaller.show("/" + way[1]) }
        } else if let shelf = Shelf(rawValue: first) {
            scope = Area.clean.rawValue
            sweep.open(shelf)
        }
    }

    /// Lets a look into the cloud folders or keeps it out, and takes the picture anew that way.
    func setCountsClouds(_ isOn: Bool) {
        ground.change { $0.countsClouds = isOn }
        if let map = atlas.map { atlas.look(at: map.location) }
    }
}
