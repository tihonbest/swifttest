import SwiftUI
import CoreMotion
import AVFoundation
import UIKit

@main
struct DemoApp: App {
    var body: some Scene {
        WindowGroup { RootView() }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            BallView()
                .tabItem { Label("Шарик", systemImage: "circle.fill") }
            DrawView()
                .tabItem { Label("Рисунок", systemImage: "pencil") }
            ToolsView()
                .tabItem { Label("Фишки", systemImage: "wand.and.stars") }
            InfoView()
                .tabItem { Label("Устройство", systemImage: "iphone") }
        }
    }
}

// MARK: - 1. Шарик, который катается по наклону (акселерометр)

final class Motion: ObservableObject {
    private let mgr = CMMotionManager()
    private let haptic = UIImpactFeedbackGenerator(style: .medium)
    @Published var pos = CGPoint(x: 150, y: 300)
    private var vel = CGVector(dx: 0, dy: 0)
    var size = CGSize(width: 300, height: 600)
    let radius: CGFloat = 24

    func start() {
        guard mgr.isAccelerometerAvailable else { return }
        mgr.accelerometerUpdateInterval = 1.0 / 60.0
        mgr.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let self = self, let a = data?.acceleration else { return }
            self.step(ax: a.x, ay: a.y)
        }
    }

    func stop() { mgr.stopAccelerometerUpdates() }

    private func step(ax: Double, ay: Double) {
        vel.dx += CGFloat(ax) * 0.8
        vel.dy -= CGFloat(ay) * 0.8
        vel.dx *= 0.985
        vel.dy *= 0.985

        var p = pos
        p.x += vel.dx
        p.y += vel.dy
        let r = radius
        var hit: CGFloat = 0

        if p.x < r { p.x = r; hit = max(hit, abs(vel.dx)); vel.dx = -vel.dx * 0.6 }
        if p.x > size.width - r { p.x = size.width - r; hit = max(hit, abs(vel.dx)); vel.dx = -vel.dx * 0.6 }
        if p.y < r { p.y = r; hit = max(hit, abs(vel.dy)); vel.dy = -vel.dy * 0.6 }
        if p.y > size.height - r { p.y = size.height - r; hit = max(hit, abs(vel.dy)); vel.dy = -vel.dy * 0.6 }

        if hit > 6 { haptic.impactOccurred() }
        pos = p
    }
}

struct BallView: View {
    @StateObject private var motion = Motion()

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(.systemBackground)
                Text("Наклоняй телефон")
                    .foregroundColor(.secondary)
                Circle()
                    .fill(LinearGradient(colors: [.orange, .pink],
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
                    .frame(width: motion.radius * 2, height: motion.radius * 2)
                    .shadow(radius: 4)
                    .position(motion.pos)
            }
            .onAppear {
                motion.size = geo.size
                motion.pos = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                motion.start()
            }
            .onDisappear { motion.stop() }
        }
    }
}

// MARK: - 2. Рисование пальцем

struct Stroke: Identifiable {
    let id = UUID()
    var points: [CGPoint]
    var color: Color
}

struct DrawView: View {
    @State private var strokes: [Stroke] = []
    @State private var current: Stroke? = nil
    @State private var color: Color = .blue

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ColorPicker("Цвет", selection: $color)
                Spacer()
                Button("Отменить") { _ = strokes.popLast() }
                    .disabled(strokes.isEmpty)
                Button("Очистить") { strokes.removeAll() }
                    .padding(.leading, 12)
            }
            .padding()

            ZStack {
                Color(.secondarySystemBackground)
                ForEach(strokes) { s in strokePath(s) }
                if let c = current { strokePath(c) }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if current == nil {
                            current = Stroke(points: [v.location], color: color)
                        } else {
                            current?.points.append(v.location)
                        }
                    }
                    .onEnded { _ in
                        if let c = current { strokes.append(c) }
                        current = nil
                    }
            )
        }
    }

    private func strokePath(_ s: Stroke) -> some View {
        Path { p in p.addLines(s.points) }
            .stroke(s.color, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
    }
}

// MARK: - 3. Голос, вибрация, фонарик

final class Tools: ObservableObject {
    private let synth = AVSpeechSynthesizer()
    @Published var torchOn = false

    func speak(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "ru-RU")
        synth.stopSpeaking(at: .immediate)
        synth.speak(u)
    }

    func setTorch(_ on: Bool) {
        guard let d = AVCaptureDevice.default(for: .video), d.hasTorch else { return }
        do {
            try d.lockForConfiguration()
            d.torchMode = on ? .on : .off
            d.unlockForConfiguration()
            torchOn = on
        } catch {}
    }
}

struct ToolsView: View {
    @StateObject private var tools = Tools()
    @State private var text = "Привет! Это приложение работает на старом айфоне."

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Синтез речи")) {
                    TextField("Текст", text: $text)
                    Button("Произнести") { tools.speak(text) }
                }
                Section(header: Text("Вибрация (Taptic Engine)")) {
                    Button("Лёгкая") { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                    Button("Сильная") { UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
                    Button("Успех") { UINotificationFeedbackGenerator().notificationOccurred(.success) }
                }
                Section(header: Text("Фонарик")) {
                    Toggle("Включить", isOn: Binding(
                        get: { tools.torchOn },
                        set: { tools.setTorch($0) }
                    ))
                }
            }
            .navigationTitle("Фишки")
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 4. Информация об устройстве

struct InfoView: View {
    @State private var rows: [(String, String)] = []

    var body: some View {
        NavigationView {
            List(rows, id: \.0) { row in
                HStack {
                    Text(row.0)
                    Spacer()
                    Text(row.1).foregroundColor(.secondary)
                }
            }
            .navigationTitle("Устройство")
            .onAppear(perform: load)
        }
        .navigationViewStyle(.stack)
    }

    private func load() {
        let dev = UIDevice.current
        dev.isBatteryMonitoringEnabled = true

        var sys = utsname()
        uname(&sys)
        let model = withUnsafePointer(to: &sys.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }

        let bcf = ByteCountFormatter()
        bcf.countStyle = .binary
        let ram = bcf.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory))

        var free = "—"
        if let v = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let n = v.volumeAvailableCapacityForImportantUsage {
            free = bcf.string(fromByteCount: n)
        }

        let battery = dev.batteryLevel < 0 ? "—" : "\(Int(dev.batteryLevel * 100))%"
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "норма"
        case .fair: thermal = "тепло"
        case .serious: thermal = "горячо"
        case .critical: thermal = "критично"
        @unknown default: thermal = "?"
        }

        rows = [
            ("Модель", model),
            ("iOS", dev.systemVersion),
            ("Ядра CPU", "\(ProcessInfo.processInfo.processorCount)"),
            ("Оперативка", ram),
            ("Свободно", free),
            ("Батарея", battery),
            ("Нагрев", thermal)
        ]
    }
}
