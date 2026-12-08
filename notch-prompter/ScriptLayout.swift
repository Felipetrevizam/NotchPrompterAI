import AppKit
import SwiftUI
import PrompterCore

/// Diagramação do roteiro no prompter com o TextKit: a mesma diagramação desenha o texto e
/// responde onde fica cada caractere e cada linha. Assim os saltos (slide, fala, linha, parágrafo)
/// caem exatamente na linha certa, em vez de estimar pela fração de caracteres.
///
/// Coordenadas em pontos a partir do topo do texto (sem a margem de cima do prompter).
final class ScriptLayout {
    struct Style: Equatable {
        var fontSize: Double
        var design: Font.Design
        var lineSpacing: Double
        var alignment: PrompterTextAlignment
        var theme: PrompterTheme
    }

    let storage = NSTextStorage()
    let manager = NSLayoutManager()
    let container = NSTextContainer()

    private(set) var display = ScriptDisplay(script: "", showAnnotations: true)
    private var script = ""
    /// Texto diagramado agora.
    var currentScript: String { script }
    private var showAnnotations = true
    private var style: Style?
    private var readCount = -1
    /// Índice UTF-16 de cada `Character` do texto exibido (e o fim).
    private var utf16Offsets: [Int] = [0]
    private var cachedLineTops: [CGFloat]?

    /// Muda a cada nova diagramação (para quem guarda valores derivados).
    private(set) var version = 0
    private var geometryDirty = false

    /// A área visível mudou: a próxima atualização conta como diagramação nova.
    func invalidateGeometry() { geometryDirty = true }

    init() {
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
    }

    /// Atualiza o texto, o estilo, a largura e o esmaecimento do que já foi lido.
    /// Só refaz o que mudou.
    func update(script: String, showAnnotations: Bool, style: Style, width: CGFloat, readScriptCount: Int) {
        let width = max(width, 20)
        var changed = false
        if script != self.script || showAnnotations != self.showAnnotations || style != self.style {
            self.script = script
            self.showAnnotations = showAnnotations
            self.style = style
            display = ScriptDisplay(script: script, showAnnotations: showAnnotations)
            var offsets: [Int] = [0]
            offsets.reserveCapacity(display.text.count + 1)
            var u = 0
            for ch in display.text {
                u += ch.utf16.count
                offsets.append(u)
            }
            utf16Offsets = offsets
            storage.setAttributedString(NSAttributedString(string: display.text, attributes: baseAttributes(style)))
            applyAnnotationStyle(style)
            readCount = -1
            changed = true
        }
        if geometryDirty {
            geometryDirty = false
            changed = true
        }
        if container.size.width != width {
            container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
            changed = true
        }
        if readScriptCount != readCount {
            applyReadFade(style, readScriptCount: readScriptCount)
            readCount = readScriptCount
        }
        if changed {
            manager.ensureLayout(for: container)
            cachedLineTops = nil
            version += 1
        }
    }

    // MARK: Geometria

    /// Altura do texto.
    var textHeight: CGFloat {
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container).height
        return max(used, lineHeight)
    }

    /// Altura de uma linha (fonte + espaçamento), medida pelo TextKit.
    var lineHeight: CGFloat {
        guard let font = storage.length > 0 ? storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil
        else { return CGFloat((style?.fontSize ?? 12) + (style?.lineSpacing ?? 0)) * 1.2 }
        return manager.defaultLineHeight(for: font) + CGFloat(style?.lineSpacing ?? 0)
    }

    /// Topo de cada linha desenhada, em ordem.
    var lineTops: [CGFloat] {
        if let cachedLineTops { return cachedLineTops }
        var tops: [CGFloat] = []
        manager.ensureLayout(for: container)
        let glyphs = manager.numberOfGlyphs
        if glyphs > 0 {
            manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: glyphs)) { rect, _, _, _, _ in
                if tops.last.map({ abs($0 - rect.minY) > 0.5 }) ?? true { tops.append(rect.minY) }
            }
        }
        let extra = manager.extraLineFragmentRect
        if !extra.isEmpty, tops.last.map({ extra.minY > $0 + 0.5 }) ?? true { tops.append(extra.minY) }
        if tops.isEmpty { tops = [0] }
        cachedLineTops = tops
        return tops
    }

    /// Topo da linha onde está um caractere do roteiro.
    func lineTop(forScriptOffset offset: Int) -> CGFloat {
        let d = display.displayOffset(forScript: offset)
        let u = utf16Offsets[min(d, utf16Offsets.count - 1)]
        manager.ensureLayout(for: container)
        guard storage.length > 0 else { return 0 }
        if u >= storage.length {
            let extra = manager.extraLineFragmentRect
            if !extra.isEmpty { return extra.minY }
            let glyph = manager.glyphIndexForCharacter(at: storage.length - 1)
            return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
        }
        let glyph = manager.glyphIndexForCharacter(at: u)
        return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
    }

    /// Caractere do roteiro no começo da linha que está na altura `y`.
    func scriptOffset(atY y: CGFloat) -> Int {
        manager.ensureLayout(for: container)
        guard storage.length > 0 else { return 0 }
        let point = NSPoint(x: 0, y: max(0, y) + 1)
        let glyph = manager.glyphIndex(for: point, in: container)
        var lineRange = NSRange()
        manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &lineRange)
        let u = manager.characterIndexForGlyph(at: lineRange.location)
        return display.scriptOffset(forDisplay: characterIndex(forUTF16: u))
    }

    /// Desenha o texto com o topo em `origin`, só o trecho dentro de `visible` (coordenadas do texto).
    func draw(at origin: NSPoint, visible: NSRect) {
        guard storage.length > 0 else { return }
        let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
        guard glyphs.length > 0 else { return }
        manager.drawBackground(forGlyphRange: glyphs, at: origin)
        manager.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }

    // MARK: Estilo

    static func font(_ style: Style, italic: Bool = false) -> NSFont {
        let size = CGFloat(style.fontSize)
        var font = NSFont.systemFont(ofSize: size)
        let design: NSFontDescriptor.SystemDesign? = {
            switch style.design {
            case .serif: return .serif
            case .rounded: return .rounded
            case .monospaced: return .monospaced
            default: return nil
            }
        }()
        if let design, let descriptor = font.fontDescriptor.withDesign(design) {
            font = NSFont(descriptor: descriptor, size: size) ?? font
        }
        if italic {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        return font
    }

    private func baseAttributes(_ style: Style) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = CGFloat(style.lineSpacing)
        switch style.alignment {
        case .left: paragraph.alignment = .left
        case .center: paragraph.alignment = .center
        case .right: paragraph.alignment = .right
        }
        return [.font: Self.font(style), .paragraphStyle: paragraph, .foregroundColor: textColor(style)]
    }

    private func textColor(_ style: Style) -> NSColor {
        style.theme == .dark ? .white : .black
    }

    private func applyAnnotationStyle(_ style: Style) {
        let italic = Self.font(style, italic: true)
        for range in display.annotationRanges {
            storage.addAttribute(.font, value: italic, range: nsRange(range))
        }
    }

    /// Cor de cada trecho: lido (esmaecido), comentário (esmaecido) e texto normal.
    private func applyReadFade(_ style: Style, readScriptCount: Int) {
        guard storage.length > 0 else { return }
        let color = textColor(style)
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: storage.length))
        for range in display.annotationRanges {
            storage.addAttribute(.foregroundColor, value: color.withAlphaComponent(0.4), range: nsRange(range))
        }
        if readScriptCount > 0 {
            let end = display.displayOffset(forScript: readScriptCount)
            if end > 0 {
                storage.addAttribute(.foregroundColor, value: color.withAlphaComponent(0.3), range: nsRange(0..<end))
            }
        }
        storage.endEditing()
    }

    private func nsRange(_ range: Range<Int>) -> NSRange {
        let lo = utf16Offsets[min(range.lowerBound, utf16Offsets.count - 1)]
        let hi = utf16Offsets[min(range.upperBound, utf16Offsets.count - 1)]
        return NSRange(location: lo, length: max(0, hi - lo))
    }

    private func characterIndex(forUTF16 u: Int) -> Int {
        var lo = 0, hi = utf16Offsets.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if utf16Offsets[mid] <= u { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}

/// Mostra o roteiro dentro do prompter, deslocado por `offset`. Redesenha só a janela visível.
struct ScriptViewport: NSViewRepresentable {
    @ObservedObject var viewModel: PrompterViewModel
    /// Só para o SwiftUI chamar `updateNSView` quando a rolagem muda.
    var offset: CGFloat

    func makeNSView(context: Context) -> ViewportView {
        let view = ViewportView()
        view.viewModel = viewModel
        return view
    }

    func updateNSView(_ nsView: ViewportView, context: Context) {
        nsView.viewModel = viewModel
        nsView.needsDisplay = true
    }

    final class ViewportView: NSView {
        weak var viewModel: PrompterViewModel?

        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            viewModel?.viewportDidResize(width: bounds.width, height: bounds.height)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let viewModel else { return }
            let layout = viewModel.preparedLayout()
            let top = viewModel.textTopInset - viewModel.offset
            let origin = NSPoint(x: PrompterViewModel.textHorizontalPadding, y: top)
            let visible = NSRect(x: 0, y: -top, width: bounds.width, height: bounds.height)
            layout.draw(at: origin, visible: visible)
        }
    }
}
