import CoreGraphics

/// A8 柔化提示符。应用图标生成器和菜单栏共用此矢量源；18×18 坐标系，y 向下。
enum MoteIcon {
    static func glyph() -> CGPath {
        let rr = CGPath(roundedRect: CGRect(x: 1, y: 2, width: 15, height: 12), cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
        let tail = CGMutablePath()
        tail.move(to: CGPoint(x: 4, y: 12)); tail.addLine(to: CGPoint(x: 7.8, y: 14)); tail.addLine(to: CGPoint(x: 4, y: 16.8)); tail.closeSubpath()
        let bubble = rr.union(tail)
        let chev = CGMutablePath()
        chev.move(to: CGPoint(x: 5.5, y: 5.7)); chev.addLine(to: CGPoint(x: 8, y: 8)); chev.addLine(to: CGPoint(x: 5.5, y: 10.3))
        let chevS = chev.copy(strokingWithWidth: 1.7, lineCap: .round, lineJoin: .round, miterLimit: 10)
        let dot = CGPath(ellipseIn: CGRect(x: 10.2, y: 8.8, width: 2.2, height: 2.2), transform: nil)
        return bubble.subtracting(chevS.union(dot))
    }
}
