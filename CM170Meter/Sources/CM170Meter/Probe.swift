#if os(macOS)
import Foundation
import CM170Core
import CM170HID

/// `CM170Meter --probe [count]` : talks to the meter from the terminal and prints raw
/// frames, so the protocol can be verified (or debugged) against real hardware.
enum Probe {
    static func run() -> Never {
        // IOKit callbacks are delivered on the main run loop, so keep it alive.
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in }
        Thread.detachNewThread {
            probeMain()
            exit(0)
        }
        RunLoop.main.run()
        exit(0)
    }

    private static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private static func probeMain() {
        let args = CommandLine.arguments
        var count = 20
        if let i = args.firstIndex(of: "--probe"), i + 1 < args.count, let n = Int(args[i + 1]) { count = n }

        let log: CM170Log = { print("  [log] \($0)") }
        let provider = IOHIDDeviceProvider(log: log)
        provider.start()

        print(String(format: "Looking for CM170 (VID 0x%04X, PID 0x%04X)…", CM170.vendorID, CM170.productID))
        let deadline = Date().addingTimeInterval(5)
        while !provider.isDevicePresent && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        guard provider.isDevicePresent else {
            print("NOT FOUND. Check the cable and that the meter is on. (System Information > USB should list a Holtek device.)")
            return
        }
        print("Found.")

        let transport: HIDTransport
        do { transport = try provider.openDevice() }
        catch {
            print("OPEN FAILED: \(error.localizedDescription)")
            if let e = error as? TransportError, e == .accessDenied {
                print("Grant your terminal / this app access in System Settings > Privacy & Security > Input Monitoring.")
            }
            return
        }
        print("Opened. Report sizes (bytes, excl. report ID): \(transport.reportSizes)")
        let session = MeterSession(transport: transport, readTimeout: 1.0, log: log)
        defer { session.close() }

        do {
            let id = try session.identify()
            print("identify (K) reply: \(hex(id))")
            print("  model bytes [0x17...0x19] = \"\(String(decoding: id[0x17...0x19], as: UTF8.self))\"  (SE323 software expects \"323\")")
        } catch { print("identify failed: \(error.localizedDescription)") }

        var ok = 0
        for i in 1...max(count, 1) {
            do {
                let r = try session.readMeasurement()
                ok += 1
                let flags = [r.isOverRange ? "OVER" : nil, r.isUnderRange ? "UNDER" : nil,
                             r.isMaxMinMode ? "MAXMIN" : nil].compactMap { $0 }.joined(separator: ",")
                print(String(format: "#%02d %6.1f %@ %@ %@ seqEcho=%d  raw: %@", i, r.decibels, r.unit,
                             r.timeWeighting.rawValue, flags, r.sequenceEcho, hex(r.rawFrame)))
            } catch {
                print("#\(i) failed: \(error.localizedDescription)")
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        print("\(ok)/\(count) polls succeeded. Compare the dB value with the meter's own display.")
    }
}
#endif
