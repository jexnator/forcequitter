import Foundation
import Testing
import XPC
@testable import ForcequitterKit

/// A call as a module would declare it.
private struct Echo: HelperCall {
    let text: String

    typealias Reply = String
    static let namespace = "echo"
}

@Suite struct WireTests {
    private var router: Router {
        var router = Router()
        // Refuses the empty string, the way a real handler refuses what fails its validation.
        router.serve(Echo.self) { $0.text.isEmpty ? nil : $0.text.uppercased() }
        return router
    }

    private func roundTrip(_ call: Echo, tamper: (xpc_object_t) -> Void = { _ in }) -> (reported: Failure?, result: Result<String, Failure>) {
        let message = xpc_dictionary_create_empty(), reply = xpc_dictionary_create_empty()
        #expect(Wire.pack(call, into: message))
        tamper(message)
        let reported = Wire.answer(message, into: reply, using: router)
        return (reported, Wire.unpack(Echo.self, from: reply))
    }

    @Test func aCallReachesItsHandlerAndTheReplyComesBack() throws {
        let (reported, result) = roundTrip(Echo(text: "kill switch"))
        #expect(reported == nil)
        #expect(try result.get() == "KILL SWITCH")
    }

    @Test func theHelperSaysWhoItIsAndWhatItServes() throws {
        var router = router
        let served = router.namespaces + [Hello.namespace]
        router.serve(Hello.self) { _ in Hello.Reply(version: Wire.version, user: 0, namespaces: served) }
        let message = xpc_dictionary_create_empty(), reply = xpc_dictionary_create_empty()
        #expect(Wire.pack(Hello(), into: message))
        #expect(Wire.answer(message, into: reply, using: router) == nil)
        let helper = try Wire.unpack(Hello.self, from: reply).get()
        #expect(helper.version == Wire.version && helper.user == 0 && helper.namespaces == ["echo", "helper"])
    }

    @Test func aHandlerCanRefuse() {
        let (reported, result) = roundTrip(Echo(text: ""))
        #expect(reported == .refused)
        #expect(result == .failure(.refused))
    }

    @Test func whatTheHelperDoesNotKnowItDoesNotDo() {
        let message = xpc_dictionary_create_empty(), reply = xpc_dictionary_create_empty()
        #expect(Wire.pack(Echo(text: "x"), into: message))
        #expect(Wire.answer(message, into: reply, using: Router()) == .unsupported)
        #expect(Wire.unpack(Echo.self, from: reply) == .failure(.unsupported))
    }

    @Test func anotherVersionOfTheFormatIsTurnedAway() {
        let (reported, result) = roundTrip(Echo(text: "x")) { xpc_dictionary_set_int64($0, "version", Wire.version + 1) }
        #expect(reported == .incompatible)
        #expect(result == .failure(.incompatible))
    }

    @Test func aBrokenOrOversizedBodyIsMalformed() {
        let garbage = roundTrip(Echo(text: "x")) { message in
            Data("{ not json".utf8).withUnsafeBytes { xpc_dictionary_set_data(message, "body", $0.baseAddress!, $0.count) }
        }
        #expect(garbage.reported == .malformed)

        let huge = roundTrip(Echo(text: "x")) { message in
            Data(count: Wire.limit + 1).withUnsafeBytes { xpc_dictionary_set_data(message, "body", $0.baseAddress!, $0.count) }
        }
        #expect(huge.reported == .malformed)
        // The same bound holds on the way out: nothing that large is ever encoded.
        #expect(!Wire.pack(Echo(text: String(repeating: "x", count: Wire.limit)), into: xpc_dictionary_create_empty()))

        let headless = xpc_dictionary_create_empty(), reply = xpc_dictionary_create_empty()
        xpc_dictionary_set_int64(headless, "version", Wire.version)
        #expect(Wire.answer(headless, into: reply, using: router) == .malformed)
    }

    @Test func silenceIsNeverMistakenForSuccess() {
        // What a helper from before the envelope sends back when it cannot read the request.
        #expect(Wire.unpack(Echo.self, from: xpc_dictionary_create_empty()) == .failure(.incompatible))
        // XPC hands over an error object instead of a dictionary when the connection fails.
        #expect(Wire.unpack(Echo.self, from: xpc_string_create("connection invalid")) == .failure(.unreachable))
    }
}

extension Result where Success: Equatable, Failure == ForcequitterKit.Failure {
    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.success(let a), .success(let b)): a == b
        case (.failure(let a), .failure(let b)): a == b
        default: false
        }
    }
}
