import Foundation
import LoomCore
import LoomTelegram
import MtProtoKit
import Postbox
import ProxyUtils
import SwiftSignalKit
import TelegramCore

enum ProxyDatacenterProbeRoute {
    case direct
    case proxy(host: String, port: UInt16)
    case unsupported
}

struct ProxyDatacenterProbeCredentials: Equatable {
    let username: String?
    let password: String?
    let secret: Data?
    let webProxy: Bool
}

func canProbeDatacenters(route: ProxyDatacenterProbeRoute, configuredHost: String?, configuredPort: UInt16?, credentialsMatch: Bool) -> Bool {
    switch route {
    case .direct:
        return false
    case let .proxy(host, port):
        return credentialsMatch && configuredHost == host && configuredPort == port
    case .unsupported:
        return false
    }
}

private enum DatacenterStatus {
    case checking
    case unavailable
    case available(Double)
    case notChecked
}

private func datacenterLatency(network: Network, id: Int, proxy: MTSocksProxySettings?) -> Signal<DatacenterStatus, NoError> {
    return Signal { subscriber in
        let disposable = MTProxyConnectivity.pingProxy(with: network.context, datacenterId: id, settings: proxy).start(next: { value in
            if let result = value as? MTProxyConnectivityStatus {
                subscriber.putNext(result.reachable ? .available(result.roundTripTime) : .unavailable)
                subscriber.putCompletion()
            }
        })
        return ActionDisposable { disposable?.dispose() }
    } |> timeout(7.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(.unavailable))
}

func proxyDiagnosticsLibrary(accountManager: AccountManager<TelegramAccountManagerTypes>, network: Network) -> LoomLibraries {
    let rounds = ValuePromise<Int>(0, ignoreRepeated: false)
    let settingsSignal = proxySettings(accountManager: accountManager)
    let statuses = ProxyServersStatuses(network: network, servers: settingsSignal |> map { $0.servers })
    let libraries = LoomLibraries(LoomTelegramLibraries.declarations)
    libraries.implementSource("proxy.connectionInfo") { _, _, send in
        let disposable = combineLatest(queue: .mainQueue(), settingsSignal, network.connectionStatus, statuses.statuses()).start(next: { settings, connection, statuses in
            let server = settings.effectiveActiveServer
            let state: String
            switch connection {
            case .waitingForNetwork: state = "waiting"
            case .connecting: state = "connecting"
            case .updating: state = "updating"
            case .online: state = "online"
            }
            var availability = "notChecked"
            var ping = 0
            if let server, let status = statuses[server] {
                switch status {
                case .checking: availability = "checking"
                case .notAvailable: availability = "unavailable"
                case let .available(value): availability = "available"; ping = Int(value * 1000)
                }
            }
            send(.record(["state": .string(state), "hasProxy": .bool(server != nil), "server": .string(server?.host ?? ""), "kind": .string(server?.loomKind ?? ""), "availability": .string(availability), "ping": .int(ping)]))
        })
        return { disposable.dispose() }
    }
    libraries.implementSource("proxy.datacenters") { _, _, send in
        let signal = combineLatest(rounds.get(), settingsSignal)
        |> mapToSignal { _, settings -> Signal<[Value], NoError> in
            let ids = network.context.isTestingEnvironment ? [1, 2, 3] : [1, 2, 3, 4, 5]
            let configured = network.context.apiEnvironment.socksProxySettings
            let route: ProxyDatacenterProbeRoute
            let credentialsMatch: Bool
            let configuredCredentials = configured.map { ProxyDatacenterProbeCredentials(username: $0.username, password: $0.password, secret: $0.secret, webProxy: $0.webProxy) }
            if let active = settings.effectiveActiveServer {
                switch active.connection {
                case .web, .vless:
                    route = .unsupported
                    credentialsMatch = false
                case let .socks5(username, password):
                    route = .proxy(host: active.host, port: UInt16(clamping: active.port))
                    credentialsMatch = configuredCredentials == ProxyDatacenterProbeCredentials(username: username, password: password, secret: nil, webProxy: false)
                case let .mtp(secret):
                    route = .proxy(host: active.host, port: UInt16(clamping: active.port))
                    credentialsMatch = configuredCredentials == ProxyDatacenterProbeCredentials(username: nil, password: nil, secret: secret, webProxy: false)
                }
            } else {
                route = .direct
                credentialsMatch = false
            }
            let allowed = canProbeDatacenters(route: route, configuredHost: configured?.ip, configuredPort: configured?.port, credentialsMatch: credentialsMatch)
            let checks: [Signal<Value, NoError>] = ids.map { id in
                let status: Signal<DatacenterStatus, NoError> = allowed ? (.single(.checking) |> then(datacenterLatency(network: network, id: id, proxy: configured))) : .single(.notChecked)
                return status |> map { value in
                    var availability = ""
                    var ping = 0
                    switch value {
                    case .checking: availability = "checking"
                    case .unavailable: availability = "unavailable"
                    case let .available(seconds): availability = "available"; ping = Int(seconds * 1000)
                    case .notChecked: availability = "notChecked"
                    }
                    return .record(["id": .int(id), "availability": .string(availability), "ping": .int(ping)])
                }
            }
            return combineLatest(checks)
        } |> deliverOnMainQueue
        let disposable = signal.start(next: { send(.list($0)) })
        return { disposable.dispose() }
    }
    libraries.implementAction("proxy.checkDatacenters") { _, _ in rounds.set(0) }
    return libraries
}
