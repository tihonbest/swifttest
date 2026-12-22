import SwiftUI
import PencilKit

private enum InkMode: String, CaseIterable {
    case pen = "Ручка", pencil = "Карандаш", marker = "Маркер"
    case vector = "Ластик по штрихам", bitmap = "Пиксельный ластик", lasso = "Лассо"
    var icon: String {
        switch self {
        case .pen: return "pencil.tip"
        case .pencil: return "pencil"
        case .marker: return "highlighter"
        case .vector: return "eraser"
        case .bitmap: return "eraser.fill"
        case .lasso: return "lasso"
        }
    }
}

@MainActor private final class InkActions: ObservableObject {
    weak var canvas: PKCanvasView?

    func replace(_ value: PKDrawing) {
        guard let canvas, value != canvas.drawing else { return }
        let old = canvas.drawing
        canvas.undoManager?.registerUndo(withTarget: self) { $0.replace(old) }
        canvas.drawing = value
    }

    func smooth(_ strength: Double) {
        guard var strokes = canvas?.drawing.strokes, let stroke = strokes.popLast(),
              stroke.mask == nil, stroke.path.count > 2 else { return }
        let path = stroke.path
        let points = (0..<path.count).map { i -> PKStrokePoint in
            let p = path[i]
            guard i > 0, i < path.count - 1 else { return p }
            let a = path[i-1].location, b = path[i+1].location
            let t = CGFloat(strength) * 0.5
            let location = CGPoint(x: p.location.x * (1-t) + (a.x+b.x)*t/2,
                                   y: p.location.y * (1-t) + (a.y+b.y)*t/2)
            return PKStrokePoint(location: location, timeOffset: p.timeOffset, size: p.size,
                                 opacity: p.opacity, force: p.force, azimuth: p.azimuth, altitude: p.altitude)
        }
        let curve = PKStrokePath(controlPoints: points, creationDate: path.creationDate)
        strokes.append(PKStroke(ink: stroke.ink, path: curve, transform: stroke.transform, mask: nil))
        replace(PKDrawing(strokes: strokes))
    }
}

struct InkDesk: View {
    @Environment(\.appMotion) private var motion
    let initial: PKDrawing
    let paper: String
    let save: (PKDrawing) -> Void
    @StateObject private var actions = InkActions()
    @AppStorage("ink.mode") private var mode = InkMode.pen
    @AppStorage("ink.width") private var width = 2.5
    @AppStorage("ink.color") private var color = 0
    @AppStorage("ink.finger") private var finger = UIDevice.current.userInterfaceIdiom != .pad
    @AppStorage("ink.smoothing") private var smoothing = 0.6
    @State private var ruler = false
    @State private var confirmClear = false
    @State private var options = false
    private let colors: [UIColor] = [.black, .systemBlue, .systemTeal, .systemGreen, .systemOrange, .systemRed, .systemPurple, .systemYellow]
    private var tool: PKTool {
        let c = colors.indices.contains(color) ? colors[color] : .black
        switch mode {
        case .pen: return PKInkingTool(.pen, color: c, width: width)
        case .pencil: return PKInkingTool(.pencil, color: c, width: width * 1.6)
        case .marker: return PKInkingTool(.marker, color: c, width: width * 5)
        case .vector: return PKEraserTool(.vector)
        case .bitmap: return PKEraserTool(.bitmap)
        case .lasso: return PKLassoTool()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    action("Отменить", "arrow.uturn.backward") { actions.canvas?.undoManager?.undo() }
                    action("Повторить", "arrow.uturn.forward") { actions.canvas?.undoManager?.redo() }
                    action("Настройки пера", "slider.horizontal.3", options) { withAnimation(motion.panel) { options.toggle() } }
                    ForEach(InkMode.allCases, id: \.self) { item in
                        action(item.rawValue, item.icon, mode == item) { mode = item }
                    }
                    ForEach(colors.indices, id: \.self) { i in
                        Button {
                            color = i
                            if [.bitmap, .vector, .lasso].contains(mode) { mode = .pen }
                        } label: {
                            Circle().fill(Color(uiColor: colors[i])).frame(width: 21, height: 21)
                                .padding(4).overlay(Circle().stroke(color == i ? Theme.accent : .clear, lineWidth: 2))
                                .frame(width: 35, height: 42)
                                .animation(motion.tap, value: color)
                        }.buttonStyle(ElasticPressStyle(prominent: true)).accessibilityLabel(["Чёрный","Синий","Бирюзовый","Зелёный","Оранжевый","Красный","Фиолетовый","Жёлтый"][i])
                    }
                    action("Линейка", "ruler", ruler) { ruler.toggle() }
                    action("Вписать лист по ширине", "arrow.left.and.right") { actions.canvas?.zoomScale = actions.canvas?.minimumZoomScale ?? 1 }
                    action("Очистить страницу", "trash") { confirmClear = true }
                        .confirmationDialog("Очистить всю страницу?", isPresented: $confirmClear, titleVisibility: .visible) {
                            Button("Очистить", role: .destructive) { actions.replace(PKDrawing()) }
                        }
                }.padding(.horizontal, 10)
            }.background(Theme.surface)
            if options {
                VStack {
                    HStack {
                        Text("Толщина")
                        Slider(value: $width, in: 1...8, step: 0.5)
                        Toggle("Пальцем", isOn: $finger).fixedSize()
                    }
                    HStack {
                        Text("Сглаживание")
                        Slider(value: $smoothing, in: 0...1)
                        Button("К последнему штриху") { actions.smooth(smoothing) }
                    }
                }.font(.caption).padding(10)
                    .transition(motion.entrance(from: .top))
            }
            InkCanvas(initial: initial, paper: paper, tool: tool, finger: finger,
                      ruler: ruler, actions: actions, save: save)
                .environment(\.colorScheme, .light)
        }
    }

    private func action(_ label: String, _ symbol: String, _ active: Bool = false,
                        _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol).frame(width: 40, height: 42)
                .foregroundColor(active ? .white : Theme.text)
                .background(active ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                .animation(motion.tap, value: active)
        }.buttonStyle(ElasticPressStyle(prominent: true)).accessibilityLabel(label)
    }
}

private struct InkCanvas: UIViewRepresentable {
    let initial: PKDrawing
    let paper: String
    let tool: PKTool
    let finger: Bool
    let ruler: Bool
    let actions: InkActions
    let save: (PKDrawing) -> Void

    func makeUIView(context: Context) -> InkSurface {
        let surface = InkSurface(frame: .zero)
        surface.prepare(initial, save: save)
        actions.canvas = surface.canvas
        return surface
    }
    static func dismantleUIView(_ surface: InkSurface, coordinator: ()) {
        surface.flushDrawing()
    }

    func updateUIView(_ surface: InkSurface, context: Context) {
        surface.save = save
        surface.paper = paper
        let canvas = surface.canvas
        canvas.drawingPolicy = finger ? .anyInput : .pencilOnly
        canvas.tool = tool
        if canvas.isRulerActive != ruler { canvas.isRulerActive = ruler }
    }
}

private final class InkSurface: UIView, PKCanvasViewDelegate {
    let canvas = PKCanvasView()
    private let sheet = UIImageView()
    private var size = CGSize.zero
    private var lastWidth: CGFloat = 0
    var save: ((PKDrawing) -> Void)?
    private var usingTool = false
    private var pendingDrawing = false
    var paper = "" {
        didSet {
            guard oldValue != paper else { return }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            sheet.image = UIGraphicsImageRenderer(size: size, format: format).image {
                NotebookPDFExporter.drawPaper(paper, in: $0.cgContext, rect: CGRect(origin: .zero, size: size))
            }
        }
    }

    func prepare(_ drawing: PKDrawing, save: @escaping (PKDrawing) -> Void) {
        self.save = save
        clipsToBounds = true
        backgroundColor = .systemGray5
        addSubview(sheet)
        addSubview(canvas)
        size = NotebookPDFExporter.sheetSize(drawing)
        canvas.overrideUserInterfaceStyle = .light
        canvas.isOpaque = false
        canvas.backgroundColor = .clear
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.contentSize = size
        canvas.maximumZoomScale = 6
        canvas.drawing = drawing
        canvas.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(flushDrawing),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, size.width > 0 else { return }
        canvas.frame = bounds
        if lastWidth != bounds.width {
            let ratio = lastWidth == 0 ? 1 : canvas.zoomScale / canvas.minimumZoomScale
            lastWidth = bounds.width
            let fit = min(6, bounds.width / size.width)
            canvas.minimumZoomScale = fit
            canvas.zoomScale = min(6, fit * ratio)
        }
        alignPaper()
    }

    private func alignPaper() {
        let scale = canvas.zoomScale
        sheet.frame = CGRect(x: -canvas.contentOffset.x, y: -canvas.contentOffset.y,
                             width: size.width * scale, height: size.height * scale)
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { alignPaper() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { alignPaper() }
    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) { usingTool = true }
    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        usingTool = false
        flushDrawing()
    }
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        pendingDrawing = true
        // Undo, redo and programmatic edits are saved immediately.
        // PencilKit can otherwise emit many changes within a single stroke.
        if !usingTool { flushDrawing() }
    }

    @objc func flushDrawing() {
        guard pendingDrawing else { return }
        pendingDrawing = false
        save?(canvas.drawing)
    }

    deinit { NotificationCenter.default.removeObserver(self) }
}

struct NotebookOverview: View {
    let notebookID: UUID
    let current: UUID?
    let select: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = NotebookStore.shared
    @State private var query = ""
    @State private var renameTarget: NotebookPage?
    @State private var deleteTarget: NotebookPage?
    @State private var pageTitle = ""
    private var pages: [NotebookPage] { store.notebooks.first(where: { $0.id == notebookID })?.pages ?? [] }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 16)], spacing: 22) {
                    ForEach(pages.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) ||
                        $0.recognizedText.localizedCaseInsensitiveContains(query) }) { page in
                        Button {
                            select(page.id)
                            dismiss()
                        } label: {
                            VStack {
                                InkThumbnail(notebookID: notebookID, page: page)
                                    .overlay(RoundedRectangle(cornerRadius: 5)
                                        .stroke(current == page.id ? Theme.accent : Theme.line, lineWidth: current == page.id ? 3 : 1))
                                Text(page.title).font(.caption.weight(.medium)).lineLimit(1)
                            }
                        }
                        .contextMenu {
                            Button {
                                pageTitle = page.title
                                renameTarget = page
                            } label: { Label("Переименовать", systemImage: "pencil") }
                            Button(role: .destructive) {
                                deleteTarget = page
                            } label: { Label("Удалить страницу", systemImage: "trash") }
                            .disabled(pages.count <= 1)
                        }
                    }
                }.padding()
            }
            .background(Theme.bg)
            .navigationTitle("Страницы")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Страница или распознанный текст")
            .toolbar { Button("Готово") { dismiss() } }
            .alert("Название страницы", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } }), presenting: renameTarget) { page in
                TextField("Название", text: $pageTitle)
                Button("Сохранить") { store.renamePage(page.id, in: notebookID, title: pageTitle) }
                Button("Отмена", role: .cancel) {}
            }
            .confirmationDialog("Удалить страницу?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), titleVisibility: .visible, presenting: deleteTarget) { page in
                Button("Удалить", role: .destructive) {
                    if let next = store.deletePage(page.id, in: notebookID), current == page.id {
                        select(next)
                        dismiss()
                    }
                }
            } message: { page in
                Text("Рукопись «\(page.title)» и её распознанный текст будут удалены.")
            }
        }
    }
}

struct InkThumbnail: View {
    let notebookID: UUID
    let page: NotebookPage
    @State private var thumbnail: UIImage?
    var body: some View {
        Color.white.aspectRatio(840.0/1188.0, contentMode: .fit)
            .overlay {
                if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFit() }
                else { ProgressView() }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .task(id: page.id) {
                guard !Task.isCancelled, thumbnail == nil else { return }
                let drawing = NotebookStore.shared.drawing(notebookID: notebookID, pageID: page.id)
                let size = NotebookPDFExporter.sheetSize(drawing)
                let rect = CGRect(origin: .zero, size: size)
                let format = UIGraphicsImageRendererFormat()
                format.opaque = true
                format.scale = 320 / max(size.width, size.height)
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    thumbnail = UIGraphicsImageRenderer(size: size, format: format).image {
                        NotebookPDFExporter.drawPaper(page.paperStyle, in: $0.cgContext, rect: rect)
                        drawing.image(from: rect, scale: format.scale).draw(in: rect)
                    }
                }
            }
    }
}
