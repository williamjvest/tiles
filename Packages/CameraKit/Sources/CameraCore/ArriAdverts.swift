import Foundation
import Network

/// ARRI cameras advertising their CAP server over Bonjour (`_cap._tcp` in `local.`, e.g. `MINI-LF-00001`).
/// One browse for the whole app, started on first use (`NetworkCameras.search`).
public final class ArriAdverts: @unchecked Sendable {
    public static let shared = ArriAdverts()

    public struct Advert: Sendable, Equatable, Hashable {
        /// Bonjour service instance name, e.g. `"MINI-LF-00001"`.
        public var instanceName: String
        public var interface: String

        public init(instanceName: String, interface: String) {
            self.instanceName = instanceName
            self.interface = interface
        }

        /// Human-readable ARRI model name parsed from the Bonjour instance name.
        public var displayName: String {
            Self.displayName(for: instanceName)
        }

        public static func displayName(for instanceName: String) -> String {
            let u = instanceName.uppercased()
            if u.hasPrefix("MINI-LF-") || u.hasPrefix("ALEXA-MINI-LF-") { return "ALEXA Mini LF" }
            if u.hasPrefix("MINI-") || u.hasPrefix("ALEXA-MINI-") { return "ALEXA Mini" }
            if u.hasPrefix("ALEXA35-") || u.hasPrefix("ALEXA-35-") { return "ALEXA 35" }
            if u.hasPrefix("AMIRA-") { return "AMIRA" }
            if u.hasPrefix("ALEXA") { return "ALEXA" }
            return instanceName
        }
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "ArriAdverts")
    private var browser: NWBrowser?
    private var current: [Advert] = []
    private var services: [String: (endpoint: NWEndpoint, interface: NWInterface)] = [:]
    private var addresses: [String: String] = [:]
    private var asking: [String: NWConnection] = [:]

    public var adverts: [Advert] { lock.withLock { current } }
    public var resolved: [String: String] { lock.withLock { addresses } }

    public static func key(_ advert: Advert) -> String { "\(advert.instanceName)|\(advert.interface)" }

    public func start() {
        lock.withLock {
            guard browser == nil else { return }
            let parameters = NWParameters()
            parameters.includePeerToPeer = false
            let browser = NWBrowser(for: .bonjour(type: "_cap._tcp", domain: "local."), using: parameters)
            browser.browseResultsChangedHandler = { [weak self] results, _ in self?.update(results) }
            browser.stateUpdateHandler = { [weak self] state in
                if case .failed = state { self?.stopped(browser) }
            }
            self.browser = browser
            browser.start(queue: queue)
        }
    }

    public func resolveEveryAdvert() {
        let pending: [(String, NWEndpoint, NWInterface)] = lock.withLock {
            services.compactMap { key, info in
                guard addresses[key] == nil, asking[key] == nil else { return nil }
                return (key, info.endpoint, info.interface)
            }
        }
        for (key, endpoint, iface) in pending {
            resolve(key: key, endpoint: endpoint, interface: iface)
        }
    }

    private func stopped(_ dead: NWBrowser) {
        lock.withLock {
            guard browser === dead else { return }
            browser = nil
            current = []
            services = [:]
        }
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var found: [Advert] = []
        var svcMap: [String: (NWEndpoint, NWInterface)] = [:]
        for result in results {
            guard case .service(let name, _, _, let iface) = result.endpoint else { continue }
            let ifaces = result.interfaces.isEmpty ? (iface.map { [$0] } ?? []) : Array(result.interfaces)
            for netIf in ifaces where netIf.type != .cellular {
                let advert = Advert(instanceName: name, interface: netIf.name)
                let k = Self.key(advert)
                found.append(advert)
                svcMap[k] = (result.endpoint, netIf)
            }
        }
        lock.withLock {
            let liveKeys = Set(svcMap.keys)
            current = found
            services = svcMap
            // Drop cached IPs for adverts that have left so a camera rebooting onto a new DHCP lease re-resolves.
            addresses = addresses.filter { liveKeys.contains($0.key) }
        }
        resolveEveryAdvert()
    }

    private func resolve(key: String, endpoint: NWEndpoint, interface: NWInterface) {
        let params = NWParameters.tcp
        params.requiredInterface = interface
        let conn = NWConnection(to: endpoint, using: params)
        lock.withLock { asking[key] = conn }
        queue.asyncAfter(deadline: .now() + 5) { [weak self, weak conn] in
            guard let conn else { return }
            let timedOut: Bool = self?.lock.withLock {
                guard self?.asking[key] === conn else { return false }
                self?.asking[key] = nil
                return true
            } ?? false
            if timedOut { conn.cancel() }
        }
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if let ip = Self.ipv4(of: conn.currentPath?.remoteEndpoint) {
                    self?.lock.withLock {
                        self?.addresses[key] = ip
                        self?.asking[key] = nil
                    }
                } else {
                    self?.lock.withLock { self?.asking[key] = nil }
                }
                conn.cancel()
            case .failed:
                self?.lock.withLock {
                    if self?.asking[key] === conn { self?.asking[key] = nil }
                }
                conn.cancel()
            case .cancelled:
                self?.lock.withLock {
                    if self?.asking[key] === conn { self?.asking[key] = nil }
                }
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private static func ipv4(of endpoint: NWEndpoint?) -> String? {
        guard case .hostPort(let host, _) = endpoint, case .ipv4(let addr) = host else { return nil }
        let raw = addr.rawValue
        guard raw.count == 4 else { return nil }
        return "\(raw[0]).\(raw[1]).\(raw[2]).\(raw[3])"
    }
}
