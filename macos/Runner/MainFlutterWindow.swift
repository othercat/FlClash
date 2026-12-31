import Cocoa
import FlutterMacOS
import window_manager
import LaunchAtLogin

class MainFlutterWindow: NSWindow {
    private var powerObservers: [NSObjectProtocol] = []
    private var cpuTimer: Timer?

    deinit {
        cpuTimer?.invalidate()
        for observer in powerObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    private func observePower(_ messenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(name: "flclash/power", binaryMessenger: messenger)
        let center = NSWorkspace.shared.notificationCenter
        for (notification, event) in [
            (NSWorkspace.willSleepNotification, "sleep"),
            (NSWorkspace.didWakeNotification, "wake"),
            (NSWorkspace.screensDidSleepNotification, "dark"),
            (NSWorkspace.screensDidWakeNotification, "light")
        ] {
            powerObservers.append(center.addObserver(forName: notification, object: nil, queue: .main) { _ in
                channel.invokeMethod(event, arguments: nil)
            })
        }
        var previous = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        var start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var lastReport: UInt64 = 0
        cpuTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            defer { previous = cpu; start = now }
            guard now > start, cpu >= previous else { return }
            let percent = (cpu - previous) * 100 / (now - start)
            if percent >= 25 && (lastReport == 0 || now - lastReport >= 60_000_000_000) {
                lastReport = now
                channel.invokeMethod("cpu", arguments: Int(percent))
            }
        }
        cpuTimer?.tolerance = 3
    }

    override func awakeFromNib() {
        let flutterViewController = FlutterViewController()
        let windowFrame = self.frame
        self.contentViewController = flutterViewController
        self.setFrame(windowFrame, display: true)
        
        FlutterMethodChannel(
            name: "launch_at_startup", binaryMessenger: flutterViewController.engine.binaryMessenger
        )
        .setMethodCallHandler { (_ call: FlutterMethodCall, result: @escaping FlutterResult) in
            switch call.method {
            case "launchAtStartupIsEnabled":
                result(LaunchAtLogin.isEnabled)
            case "launchAtStartupSetEnabled":
                if let arguments = call.arguments as? [String: Any] {
                    LaunchAtLogin.isEnabled = arguments["setEnabledValue"] as! Bool
                }
                result(nil)
            default:
                result(FlutterMethodNotImplemented)
            }
        }
        
        observePower(flutterViewController.engine.binaryMessenger)
        RegisterGeneratedPlugins(registry: flutterViewController)
        super.awakeFromNib()
    }
    override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(place, relativeTo: otherWin)
        hiddenWindowAtLaunch()
    }
}
