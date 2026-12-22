import BatteryCore
import BoostCore
import FansCore
import Foundation
import ForcequitterKit
import Hardware
import LockdownCore
import ProcessesCore
import RadarCore
import ToolsCore
@preconcurrency import XPC

/// Privileged helper. launchd starts it as root when the app connects and it exits again once idle,
/// so no root process lingers. It answers the typed calls of the modules registered below and
/// nothing else: no shell, no generic file or key access.
enum Helper {
    /// Staying up a little longer than launchd's respawn throttle keeps back-to-back requests fast.
    private static let idleTimeout = DispatchTimeInterval.seconds(30)

    static func serve() -> Never {
        // Only the Forcequitter app signed by the same team may talk to us. An ad-hoc build has
        // no team to pin, so it must not serve anyone.
        guard let requirement = Identity.requirement(for: Identity.app) else { exit(EX_CONFIG) }

        let queue = DispatchQueue(label: Identity.helper)
        let listener = xpc_connection_create_mach_service(Identity.helper, queue, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        // Set on the listener, the requirement makes XPC drop every request from any other sender.
        guard xpc_connection_set_peer_code_signing_requirement(listener, requirement) == 0 else { exit(EX_CONFIG) }

        // What is held for an app (fan speeds, a discharge) is taken back when that app goes
        // away. Should a helper before this one have died while it held something, that is
        // undone before anything else.
        let sensors = SystemSensors()
        let fans = FanKeeper(bus: sensors, queue: queue)
        let battery = BatteryKeeper(drain: sensors.map { Drain(bus: $0) }, queue: queue)
        let fence = FenceKeeper(queue: queue)
        queue.sync {
            fans.recover()
            battery.recover()
            fence.recover()
        }

        var router = Router()
        router.serve(ProcessesCall.self) { $0.perform() }
        router.serve(UsageCall.self) { $0.perform() }
        router.serve(ToolsCall.self) { $0.perform() }
        router.serve(BoostCall.self) { $0.perform() }
        router.serve(FansCall.self) { fans.answer($0, from: $1) }
        router.serve(BatteryCall.self) { battery.answer($0, from: $1) }
        router.serve(LockdownCall.self) { $0.perform() }
        router.serve(RadarCall.self) { fence.answer($0, from: $1) }
        let served = router.namespaces + [Hello.namespace]
        router.serve(Hello.self) { _ in Hello.Reply(version: Wire.version, user: getuid(), namespaces: served) }
        let routes = router

        let idle = DispatchSource.makeTimerSource(queue: queue)
        idle.setEventHandler {
            // Never while something is held: the lease is what keeps it safe.
            guard Lease.active == 0 else { return idle.schedule(deadline: .now() + idleTimeout) }
            exit(EX_OK)
        }
        idle.schedule(deadline: .now() + idleTimeout)
        idle.resume()

        // Told to end (the helper is being switched off, the Mac shuts down): every connection
        // is closed first, which takes back whatever is held.
        final class Peers: @unchecked Sendable { var all: [ObjectIdentifier: Peer] = [:] }
        let peers = Peers()
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        term.setEventHandler {
            peers.all.values.forEach { $0.end() }
            exit(EX_OK)
        }
        term.resume()

        xpc_connection_set_event_handler(listener) { connection in
            guard xpc_get_type(connection) == XPC_TYPE_CONNECTION else { return }
            let peer = Peer { xpc_connection_cancel(connection) }
            let id = ObjectIdentifier(connection)
            peers.all[id] = peer
            xpc_connection_set_target_queue(connection, queue)
            xpc_connection_set_event_handler(connection) { message in
                guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else {
                    // Anything else is XPC saying that the app is gone, whichever way it went.
                    peers.all[id] = nil
                    return peer.end()
                }
                guard let reply = xpc_dictionary_create_reply(message) else { return }
                let failure = Wire.answer(message, into: reply, using: routes, from: peer)
                xpc_connection_send_message(connection, reply)
                idle.schedule(deadline: .now() + idleTimeout)
                // An app of another version is talking: make room, so launchd starts the helper
                // that ships with it on the next request.
                if failure == .incompatible {
                    xpc_connection_send_barrier(connection) {
                        peers.all.values.forEach { $0.end() }
                        exit(EX_OK)
                    }
                }
            }
            xpc_connection_activate(connection)
        }
        xpc_connection_activate(listener)
        dispatchMain()
    }
}

Helper.serve()
