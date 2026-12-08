import PhotosUI
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Settings for the Notes screen (changed in the Settings tab).
enum CoverSettings {
    static let enabled = "coverEnabled"           // Bool, on by default
    static let idleSeconds = "coverIdleSeconds"   // Int, 3 by default
    static let onBackground = "coverOnBackground" // Bool, on by default
    static let onLaunch = "coverOnLaunch"         // Bool, on by default
    static let idleChoices = [3, 5, 10, 15, 30, 60, 120, 300]

    static func flag(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
    static var idle: Int {
        let v = UserDefaults.standard.integer(forKey: idleSeconds)
        return v > 0 ? v : 3
    }
    static func label(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds) seconds" : seconds == 60 ? "1 minute" : "\(seconds / 60) minutes"
    }
}

/// Covers the whole app (sheets and full-screen views too) with a plain Notes
/// screen when nobody has touched or typed for a few seconds, when the app goes
/// to the background, and when it opens. Tapping "Notes" 5 times shows an empty
/// note; typing today's date there as MMDDYYYY followed by the Notes word
/// (Settings) brings the app back exactly as it was. Everything underneath keeps running.
@MainActor
final class PrivacyCover: ObservableObject {
    static let shared = PrivacyCover()

    enum Mode { case notes, unlock }
    @Published var mode: Mode = .notes
    private(set) var isShown = false

    private var window: UIWindow?
    private weak var mainWindow: UIWindow?
    private var recognizer: ActivityRecognizer?
    private var timer: Timer?
    private var lastActivity = Date()
    private var startAttempts = 0
    private var titleTap: TitleTapTarget?
    private var doubleTap: TitleTapTarget?
    /// Where the tab titles are on screen (window coordinates), so tapping them
    /// quickly to open the album doesn't count as a double tap.
    var titleFrames: [String: CGRect] = [:]
    private var titleTaps: [Date] = []

    /// Today's code on this phone: the date as MMDDYYYY.
    static func todayCode() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "MMddyyyy"
        return f.string(from: Date())
    }

    /// Called once the app's window exists.
    func start() {
        guard window == nil else { return }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let main = scene.windows.first else {
            startAttempts += 1
            if startAttempts < 50 {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(100))
                    self.start()
                }
            }
            return
        }
        mainWindow = main

        // Every touch anywhere in the app counts as activity (never blocks the touch).
        let rec = ActivityRecognizer { [weak self] in self?.activity() }
        main.addGestureRecognizer(rec)
        recognizer = rec

        // Double tap anywhere (except on a tab title or in a text box) locks at once.
        let dTarget = TitleTapTarget { [weak self] g in self?.doubleTapped(g) }
        let dbl = UITapGestureRecognizer(target: dTarget, action: #selector(TitleTapTarget.fire(_:)))
        dbl.numberOfTapsRequired = 2
        dbl.cancelsTouchesInView = false
        dbl.delaysTouchesBegan = false
        dbl.delaysTouchesEnded = false
        dbl.delegate = dTarget
        main.addGestureRecognizer(dbl)
        doubleTap = dTarget

        // Typing (the keyboard is a separate window, so it isn't seen as touches).
        let nc = NotificationCenter.default
        for name in [UITextField.textDidChangeNotification, UITextView.textDidChangeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.activity() }
            }
        }
        // Cover before iOS takes the app-switcher snapshot.
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if CoverSettings.flag(CoverSettings.enabled) && CoverSettings.flag(CoverSettings.onBackground) {
                    self?.show()
                }
            }
        }

        let cover = UIWindow(windowScene: scene)
        cover.windowLevel = .alert + 1
        let host = UIHostingController(rootView: NotesCoverView(cover: self))
        host.view.backgroundColor = .systemBackground
        cover.rootViewController = host
        cover.isHidden = true
        // Taps on the "Notes" title, seen by UIKit on the window itself so the
        // text editor and SwiftUI can't swallow them.
        let target = TitleTapTarget { [weak self] g in self?.tapped(g) }
        let tap = UITapGestureRecognizer(target: target, action: #selector(TitleTapTarget.fire(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = target
        cover.addGestureRecognizer(tap)
        titleTap = target
        window = cover

        if CoverSettings.flag(CoverSettings.enabled) && CoverSettings.flag(CoverSettings.onLaunch) {
            show()
        }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func doubleTapped(_ g: UITapGestureRecognizer) {
        guard !isShown, let main = mainWindow else { return }
        let p = g.location(in: main)
        if titleFrames.values.contains(where: { $0.insetBy(dx: 0, dy: -8).contains(p) }) { return }
        var v = main.hitTest(p, with: nil)
        while let view = v {
            if view is UITextField || view is UITextView { return }   // selecting words while typing
            v = view.superview
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        show()
    }

    /// Height of the title row, measured from the top of the safe area.
    static let titleRowHeight: CGFloat = 64

    /// 5 taps in a row on the title (each within 1.5 s of the last) open the code note.
    private func tapped(_ g: UITapGestureRecognizer) {
        guard isShown, mode == .notes, let window else { return }
        let p = g.location(in: window)
        guard p.y <= window.safeAreaInsets.top + Self.titleRowHeight else { titleTaps = []; return }
        let now = Date()
        if let last = titleTaps.last, now.timeIntervalSince(last) > 1.5 { titleTaps = [] }
        titleTaps.append(now)
        if titleTaps.count >= 5 {
            titleTaps = []
            mode = .unlock
        }
    }

    func activity() {
        lastActivity = Date()
    }

    func show() {
        guard !isShown, let window else { return }
        isShown = true
        mode = .notes
        titleTaps = []
        mainWindow?.endEditing(true)        // close the app's keyboard
        window.isHidden = false
        window.makeKey()
    }

    func unlock() {
        guard isShown else { return }
        isShown = false
        window?.endEditing(true)
        window?.isHidden = true
        mode = .notes
        mainWindow?.makeKey()
        lastActivity = Date()
    }

    private func tick() {
        guard !isShown, CoverSettings.flag(CoverSettings.enabled),
              UIApplication.shared.applicationState == .active else {
            if !isShown { lastActivity = Date() }   // idle time counts only while in use
            return
        }
        // A finger held still (e.g. holding to compare) is activity too.
        if recognizer?.touching == true { lastActivity = Date() }
        // The photo picker and share sheet run outside the app: their touches can't be seen.
        if systemSheetOpen() { lastActivity = Date() }
        if Date().timeIntervalSince(lastActivity) >= Double(CoverSettings.idle) {
            show()
        }
    }

    private func systemSheetOpen() -> Bool {
        var vc = mainWindow?.rootViewController?.presentedViewController
        while let v = vc {
            if Self.isSystemSheet(v) { return true }
            vc = v.presentedViewController
        }
        return false
    }

    private static func isSystemSheet(_ vc: UIViewController) -> Bool {
        if vc is PHPickerViewController || vc is UIActivityViewController
            || vc is UIDocumentPickerViewController || vc is UIImagePickerController { return true }
        return vc.children.contains { isSystemSheet($0) }
    }
}

/// Target and delegate for the title tap recognizer (runs alongside everything).
@MainActor
final class TitleTapTarget: NSObject, UIGestureRecognizerDelegate {
    private let handler: (UITapGestureRecognizer) -> Void
    init(_ handler: @escaping (UITapGestureRecognizer) -> Void) { self.handler = handler }
    @objc func fire(_ g: UITapGestureRecognizer) { handler(g) }
    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Watches touches without taking part in them.
final class ActivityRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let onActivity: () -> Void
    private(set) var touching = false

    init(onActivity: @escaping () -> Void) {
        self.onActivity = onActivity
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        touching = true
        onActivity()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        onActivity()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(event)
    }

    private func finish(_ event: UIEvent) {
        onActivity()
        let stillDown = (event.allTouches ?? []).contains { $0.phase != .ended && $0.phase != .cancelled }
        if !stillDown {
            touching = false
            state = .failed      // done with this touch sequence; never "recognizes"
        }
    }

    override func reset() {
        touching = false
    }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The cover: looks like a plain notes app. What's typed in the note is kept on
/// this phone only. 5 taps on "Notes" switch to an empty note that takes the code.
struct NotesCoverView: View {
    @ObservedObject var cover: PrivacyCover
    @AppStorage("notesText") private var notes = ""
    @State private var code = ""
    @FocusState private var focused: Bool
    @State private var fade = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Taps on this row are counted by PrivacyCover (UIKit), not here.
            Text("Notes")
                .font(.largeTitle.bold())
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 4)
            // One editor whose text switches between the note and the code, so
            // focus isn't lost to a view being swapped in.
            TextEditor(text: cover.mode == .notes ? $notes : $code)
                .focused($focused)
                .font(.body)
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled(cover.mode == .unlock)
                .textInputAutocapitalization(cover.mode == .unlock ? .never : .sentences)
                .opacity(fade ? 0 : 1)
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(.systemBackground))
        .onChange(of: cover.mode) { _, m in
            code = ""
            guard m == .unlock else { return }
            // Feels like opening a new, empty note: a tap, a quick fade, the keyboard.
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            fade = true
            focused = false
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                withAnimation(.easeIn(duration: 0.25)) { fade = false }
                try? await Task.sleep(for: .milliseconds(120))
                focused = true
            }
        }
        .onChange(of: code) { _, c in
            if c.trimmingCharacters(in: .whitespacesAndNewlines) == PrivacyCover.todayCode() + NotesWord.current {
                code = ""
                focused = false
                cover.unlock()
            }
        }
    }
}

/// The word typed after the date on the Notes screen ("booom" until changed in
/// Settings). Kept in the Keychain, this device only.
enum NotesWord {
    static let defaultWord = "booom"
    private static let service = "LocalImageEdit.notesWord"
    private static var cached: String?

    static var current: String {
        if let cached { return cached }
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let word = SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess
            ? (out as? Data).flatMap { String(data: $0, encoding: .utf8) } : nil
        cached = word ?? defaultWord
        return cached!
    }

    static func isValid(_ word: String) -> Bool {
        (1...32).contains(word.count) && word.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func set(_ word: String) {
        SecItemDelete(query() as CFDictionary)
        var q = query()
        q[kSecValueData as String] = Data(word.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
        cached = word
    }

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "default"]
    }
}
