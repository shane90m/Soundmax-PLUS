import Foundation
import CoreGraphics
enum PanelPlacement {
    static func frame(anchor:CGRect, visible:CGRect, size:CGSize)->CGRect {
        let area=visible.insetBy(dx:8,dy:8)
        let width=min(size.width,area.width),height=min(size.height,area.height)
        let x=max(area.minX,min(area.maxX-width,floor(anchor.midX-width/2)))
        let top=min(area.maxY,max(area.minY+height,anchor.minY-6))
        return CGRect(x:x,y:top-height,width:width,height:height)
    }
}
