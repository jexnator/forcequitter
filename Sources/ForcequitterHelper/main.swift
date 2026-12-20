import BoostCore
import Foundation
import ForcequitterKit
import ProcessesCore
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

        var router = Router()
        router.serve(ProcessesCall.self) { $0.perform() }
        router.serve(ToolsCall.self) { $0.perform() }
        router.serve(BoostCall.self) { $0.perform() }
        let served = router.namespaces + [Hello.namespace]
        router.serve(Hello.self) { _ in Hello.Reply(version: Wire.version, user: getuid(), namespaces: served) }
        let routes = router

        let idle = DispatchSource.makeTimerSource(queue: queue)
        idle.setEventHandler { exit(EX_OK) }
        idle.schedule(deadline: .now() + idleTimeout)
        idle.resume()

        xpc_connection_set_event_handler(listener) { peer in
            guard xpc_get_type(peer) == XPC_TYPE_CONNECTION else { return }
            xpc_connection_set_target_queue(peer, queue)
            xpc_connection_set_event_handler(peer) { message in
                guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, let reply = xpc_dictionary_create_reply(message) else { return }
                let failure = Wire.answer(message, into: reply, using: routes)
                xpc_connection_send_message(peer, reply)
                idle.schedule(deadline: .now() + idleTimeout)
                // An app of another version is talking: make room, so launchd starts the helper
                // that ships with it on the next request.
                if failure == .incompatible { xpc_connection_send_barrier(peer) { exit(EX_OK) } }
            }
            xpc_connection_activate(peer)
        }
        xpc_connection_activate(listener)
        dispatchMain()
    }
}

Helper.serve()
