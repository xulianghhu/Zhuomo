import AppKit

let folder = URL(fileURLWithPath:CommandLine.arguments[1])
let ivory = NSColor(srgbRed:1,green:0.974,blue:0.89,alpha:1)
let wash = NSGradient(starting:NSColor(srgbRed:0.046,green:0.23,blue:0.206,alpha:1),
                      ending:NSColor(srgbRed:0.105,green:0.34,blue:0.289,alpha:1))!
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let n = size*scale
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,
                                   hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let context = NSGraphicsContext(bitmapImageRep:rep)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x:CGFloat(n)/1024,y:CGFloat(n)/1024)
        let base = NSBezierPath(roundedRect:NSRect(x:66,y:66,width:892,height:892),xRadius:201,yRadius:201)
        wash.draw(in:base,angle:78)
        let rim = NSBezierPath(roundedRect:NSRect(x:94,y:94,width:836,height:836),xRadius:174,yRadius:174)
        ivory.withAlphaComponent(0.45).setStroke(); rim.lineWidth = 4; rim.stroke()
        let glyph = NSAttributedString(string:"墨",attributes:[
            .font:NSFont(name:"Songti SC Bold",size:558) ?? NSFont.boldSystemFont(ofSize:558),
            .foregroundColor:ivory])
        glyph.draw(at:NSPoint(x:470-glyph.size().width/2,y:534-glyph.size().height/2))
        let seal = NSBezierPath(roundedRect:NSRect(x:723,y:183,width:136,height:136),xRadius:32,yRadius:32)
        NSColor(srgbRed:0.89,green:0.32,blue:0.17,alpha:1).setFill(); seal.fill()
        let brush = NSBezierPath()
        brush.move(to:NSPoint(x:746,y:211))
        brush.curve(to:NSPoint(x:780,y:247),controlPoint1:NSPoint(x:766,y:220),controlPoint2:NSPoint(x:751,y:245))
        brush.line(to:NSPoint(x:824,y:287))
        brush.curve(to:NSPoint(x:837,y:274),controlPoint1:NSPoint(x:834,y:295),controlPoint2:NSPoint(x:845,y:284))
        brush.line(to:NSPoint(x:794,y:233))
        brush.curve(to:NSPoint(x:746,y:211),controlPoint1:NSPoint(x:786,y:206),controlPoint2:NSPoint(x:775,y:207))
        ivory.setFill(); brush.fill()
        NSGraphicsContext.current = nil
        let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try rep.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(filename))
    }
}
