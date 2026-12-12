import Foundation
import CoreGraphics

/// Faixa do topo do prompter escondida pela câmera (o "notch" do MacBook) ou fora da tela.
/// O prompter fica colado no topo da tela, um pouco acima da borda; nas telas com câmera, a
/// faixa da câmera cobre as primeiras linhas se o texto começar logo no alto.
public enum CameraArea {
    /// Folga entre a câmera e a primeira linha.
    public static let margin: CGFloat = 4
    /// Espaço mínimo no topo, mesmo sem câmera (a borda escondida acima da tela + folga).
    public static let minimumClearance: CGFloat = 8

    /// Retângulo da câmera em coordenadas de tela (nil se a tela não tem câmera na borda).
    /// `leftAreaWidth`/`rightAreaWidth` são as larguras de `auxiliaryTopLeftArea`/`RightArea`.
    public static func cameraRect(screenFrame: CGRect, safeAreaTop: CGFloat,
                                  leftAreaWidth: CGFloat, rightAreaWidth: CGFloat) -> CGRect? {
        guard safeAreaTop > 0 else { return nil }
        var minX = screenFrame.minX
        var maxX = screenFrame.maxX
        // Sem as áreas auxiliares, considera a largura toda (mais seguro).
        if leftAreaWidth > 0 || rightAreaWidth > 0 {
            minX = screenFrame.minX + leftAreaWidth
            maxX = screenFrame.maxX - rightAreaWidth
        }
        guard maxX > minX else { return nil }
        return CGRect(x: minX, y: screenFrame.maxY - safeAreaTop, width: maxX - minX, height: safeAreaTop)
    }

    /// Altura, a partir do topo da janela, que não aparece: a parte acima da tela e, se a janela
    /// cruza a câmera na horizontal, a faixa da câmera.
    public static func hiddenHeight(windowFrame: CGRect, screenFrame: CGRect, camera: CGRect?) -> CGFloat {
        let offscreen = max(0, windowFrame.maxY - screenFrame.maxY)
        guard let camera, windowFrame.minX < camera.maxX, windowFrame.maxX > camera.minX else {
            return offscreen
        }
        return max(offscreen, windowFrame.maxY - camera.minY)
    }

    /// Onde o conteúdo pode começar (do topo da janela): abaixo da parte escondida, com folga.
    public static func topClearance(hiddenHeight: CGFloat) -> CGFloat {
        max(hiddenHeight + margin, minimumClearance)
    }

    /// Altura mínima útil do prompter: o espaço do topo, um cabeçalho e `lines` linhas de texto.
    public static func minimumUsefulHeight(topClearance: CGFloat, headerHeight: CGFloat,
                                           lineHeight: CGFloat, lines: Int = 4) -> CGFloat {
        let raw = topClearance + headerHeight + CGFloat(lines) * lineHeight
        return (raw / 10).rounded(.up) * 10
    }
}
