import AppKit
func mark(_ small:Bool) {
    let path=NSBezierPath()
    path.move(to:.init(x:68,y:72))
    path.curve(to:.init(x:50,y:50),controlPoint1:.init(x:42,y:94),controlPoint2:.init(x:14,y:58))
    path.curve(to:.init(x:32,y:28),controlPoint1:.init(x:86,y:42),controlPoint2:.init(x:58,y:6))
    path.lineWidth=small ? 10:11
    path.lineCapStyle = .round
    for (x,h) in [(13,7),(87,7)] {
        path.move(to:.init(x:x,y:50-h))
        path.line(to:.init(x:x,y:50+h))
    }
    (small ? NSColor.black : NSColor.white).setStroke()
    path.stroke()
}
func png(_ n:Int,menu:Bool=false)->Data {
    let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)!
    let ctx=NSGraphicsContext.current!.cgContext
    let unit=CGFloat(n)/100
    ctx.scaleBy(x:unit,y:unit)
    if menu {NSColor.black.setStroke();mark(true)}
    else {
        let tile=NSBezierPath(roundedRect:NSRect(x:8,y:8,width:84,height:84),xRadius:19,yRadius:19)
        NSGradient(colors:[NSColor(srgbRed:0.035,green:0.03,blue:0.11,alpha:1),NSColor(srgbRed:0.16,green:0.10,blue:0.36,alpha:1),NSColor(srgbRed:0.39,green:0.26,blue:0.83,alpha:1)])!.draw(in:tile,angle:65)
        NSColor.white.withAlphaComponent(0.24).setStroke();tile.lineWidth=0.6;tile.stroke()
        ctx.translateBy(x:13,y:13);ctx.scaleBy(x:0.74,y:0.74)
        ctx.setShadow(offset:.init(width:0,height:-unit),blur:3*unit,color:NSColor.black.withAlphaComponent(0.3).cgColor)
        mark(false)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using:.png,properties:[:])!
}
func size(_ n:Int)->Data { var x=UInt32(n).bigEndian;return Data(bytes:&x,count:4) }
let output=URL(fileURLWithPath:CommandLine.arguments[1])
var icons=Data()
for (code,n) in [("icp4",16),("icp5",32),("ic11",32),("ic12",64),("ic07",128),("ic13",256),("ic08",256),("ic14",512),("ic09",512),("ic10",1024)] {
    let data=png(n)
    icons += Data(code.utf8)+size(data.count+8)+data
    if n==256 {try data.write(to:URL(fileURLWithPath:"build/Sonoir.png"))}
}
try (Data("icns".utf8)+size(icons.count+8)+icons).write(to:output)
for scale in [1,2] {
    try png(18*scale,menu:true).write(to:output.deletingLastPathComponent().appendingPathComponent(scale==1 ? "SonoirMenu.png":"SonoirMenu@2x.png"))
}
