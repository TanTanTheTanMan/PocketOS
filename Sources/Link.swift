import CoreBluetooth
import Foundation

/// Holds a standing connection to PocketOS, asks iOS for ANCS access, and runs the PocketLink channel.
/// A plain Bluetooth bond only identifies the device (.unauth). Pocket opens the channel (.connected)
/// after the two screens were paired by comparing a code, and enforces every permission itself.
final class Link: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let name = "PocketOS-T5S3"
    static let service = CBUUID(string: "504B4554-4F53-424C-4531-000000000001")
    static let rxID = CBUUID(string: "504B4554-4F53-424C-4531-000000000004")
    static let txID = CBUUID(string: "504B4554-4F53-424C-4531-000000000005")
    private static let key = "peripheral"

    private(set) var conn = Conn.unpaired { didSet { onChange?() } }
    private(set) var ancsAllowed = false { didSet { onChange?() } }
    private(set) var rssi: Int? { didSet { if rssi != oldValue { onChange?() } } }
    private(set) var status: PocketStatus? { didSet { if status != oldValue { onChange?() } } }
    var onChange: (() -> Void)?
    var onAsk: ((Message) -> Void)?   // Pocket wants fresh data
    var onDot: ((DotMessage) -> Void)?
    var onCover: ((UInt8, String) -> Void)?   // Pocket wants the cover of this track
    var onRing: ((Bool) -> Void)?
    var onMap: ((String) -> Void)?
    var onWeb: ((String) -> Void)?
    var onUpdate: ((String) -> Void)?
    private var ringParts = Parts(Channel.ring), mapParts = Parts(Channel.mapAsk), webParts = Parts(Channel.webAsk), updateParts = Parts(Channel.updateTell)
    private var dotParts = DotParts()
    private var coverParts = Parts(Channel.coverWanted)

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?, tx: CBCharacteristic?
    private var request = UInt8.random(in: 0...255)
    private var waiting: [UInt8: (Reply) -> Void] = [:]
    private var emptyReads = 0
    private var queue: [(frame: Data, quick: Bool)] = []

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "pocketlink"])
    }

    private var savedID: UUID? {
        UserDefaults.standard.string(forKey: Self.key).flatMap(UUID.init(uuidString:))
    }

    // MARK: Channel

    /// Reading a protected value makes iOS start pairing when it is needed.
    func openChannel() {
        guard let p = peripheral, p.state == .connected else { return }
        if let tx { p.readValue(for: tx) } else { p.discoverServices([Self.service]) }
    }

    func send(_ type: Message, _ payload: Data = Data(), done: @escaping (Reply) -> Void) {
        guard conn == .connected, peripheral != nil, rx != nil else { return done(.noAnswer) }
        request &+= 1
        let id = request
        waiting[id] = done
        write(type, payload, id, fast: [.cover, .mapTile, .mapRoute, .webPage, .updateData].contains(type))
        // One resend with the same number: Pocket answers it without running it twice.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.waiting[id] != nil { self?.write(type, payload, id, careful: true) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.waiting.removeValue(forKey: id)?(.noAnswer)
        }
    }
    /// Fast writes do not wait for a receipt per frame. Pocket still answers the whole message, and the resend is a careful one.
    private func write(_ type: Message, _ payload: Data, _ id: UInt8, fast: Bool = false, careful: Bool = false) {
        guard let p = peripheral, let rx else { return }
        let quick = fast && rx.properties.contains(.writeWithoutResponse)
        queue += Channel.frames(type, request: id, payload: payload, limit: p.maximumWriteValueLength(for: .withoutResponse)).map { ($0, quick) }
        drain(careful: careful)
    }
    /// In order, and no faster than iOS takes them: it drops fast writes it has no room for.
    private func drain(careful: Bool = false) {
        guard let p = peripheral, let rx else { queue = []; return }
        while let next = queue.first {
            let quick = next.quick && !careful
            if quick, !p.canSendWriteWithoutResponse { return }
            queue.removeFirst()
            p.writeValue(next.frame, for: rx, type: quick ? .withoutResponse : .withResponse)
        }
    }
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) { drain() }

    private func closeChannel() {
        queue = []
        rx = nil
        tx = nil
        status = nil
        emptyReads = 0
        let open = waiting
        waiting = [:]
        for done in open.values { done(.noAnswer) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.service }) else { return }
        p.discoverCharacteristics([Self.rxID, Self.txID], for: s)
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        rx = service.characteristics?.first { $0.uuid == Self.rxID }
        tx = service.characteristics?.first { $0.uuid == Self.txID }
        if let tx { p.readValue(for: tx) }
    }
    func peripheral(_ p: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        closeChannel()
        if conn == .connected { conn = .unauth }
        p.discoverServices([Self.service])
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard c.uuid == Self.txID, error == nil, let data = c.value else { return }
        if data.isEmpty {
            // Pocket fills this in within a second of trusting the link.
            emptyReads += 1
            if emptyReads < 6 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.openChannel() } }
            return
        }
        if let s = PocketStatus(data) {
            status = s
            if conn != .connected {
                conn = .connected
                p.setNotifyValue(true, for: c)
                send(.hello, Data("pages".utf8)) { _ in }  // this app can draw web pages
            }
        } else if data.count >= 6, data[data.startIndex + 1] == Channel.dot {
            if let m = dotParts.add(data) { onDot?(m) }
        } else if data.count >= 6, data[data.startIndex + 1] == Channel.coverWanted {
            if let m = coverParts.add(data) { onCover?(m.id, m.text) }
        } else if data.count >= 6, data[data.startIndex + 1] == Channel.ring {
            if let m = ringParts.add(data) { onRing?(m.text == "1") }
        } else if data.count >= 6, data[data.startIndex + 1] == Channel.mapAsk {
            if let m = mapParts.add(data) { onMap?(m.text) }
        } else if data.count >= 6, data[data.startIndex + 1] == Channel.webAsk {
            if let m = webParts.add(data) { onWeb?(m.text) }
        } else if data.count >= 6, data[data.startIndex + 1] == Channel.updateTell {
            if let m = updateParts.add(data) { onUpdate?(m.text) }
        } else if data.count >= 6, data[data.startIndex + 1] == Channel.ask {
            if let what = Message(rawValue: data[data.startIndex + 5]) { onAsk?(what) }
        } else if data.count >= 6, data[data.startIndex + 1] == Channel.result {
            waiting.removeValue(forKey: data[data.startIndex + 2])?(Reply(rawValue: data[data.startIndex + 5]) ?? .malformed)
        }
    }

    func readSignal() { if let p = peripheral, p.state == .connected { p.readRSSI() } }
    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        // 127 means the reading is unavailable.
        if error == nil, RSSI.intValue != 127 { rssi = RSSI.intValue }
    }

    // MARK: Connection

    func forget() {
        UserDefaults.standard.removeObject(forKey: Self.key)
        central.stopScan()
        let old = peripheral
        peripheral = nil
        if let old { central.cancelPeripheralConnection(old) }
        closeChannel()
        ancsAllowed = false
        rssi = nil
        conn = .unpaired
    }

    /// Scans only when the user asks to pair.
    func pair() {
        guard central.state == .poweredOn else { return }
        if peripheral?.state == .connected { return openChannel() }
        if let p = central.retrieveConnectedPeripherals(withServices: [Self.service]).first { return connect(p) }
        conn = .connecting
        central.scanForPeripherals(withServices: nil)
    }

    private func resume() {
        if let p = peripheral { return connect(p) }
        if let id = savedID, let p = central.retrievePeripherals(withIdentifiers: [id]).first { return connect(p) }
        conn = .unpaired
    }

    // A pending connect never times out, so iOS completes it whenever the device is in range.
    private func connect(_ p: CBPeripheral) {
        central.stopScan()
        peripheral = p
        p.delegate = self
        ancsAllowed = p.ancsAuthorized
        conn = p.state == .connected ? .unauth : (savedID == nil ? .connecting : .disconnected)
        central.connect(p, options: [CBConnectPeripheralOptionRequiresANCS: true])
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        peripheral = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { resume(); return }
        closeChannel()
        conn = savedID == nil ? .unpaired : .disconnected
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        if (advertised ?? p.name) == Self.name { connect(p) }
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.key)
        ancsAllowed = p.ancsAuthorized
        closeChannel()
        conn = .unauth
        p.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didUpdateANCSAuthorizationFor p: CBPeripheral) {
        ancsAllowed = p.ancsAuthorized
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p == peripheral else { return }
        rssi = nil
        closeChannel()
        connect(p)
        conn = .reconnecting
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        conn = .disconnected
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if let self, self.peripheral == p { self.connect(p) }
        }
    }
}
