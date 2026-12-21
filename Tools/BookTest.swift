import Foundation
import CoreGraphics

@main struct BookTest {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("着墨 " + UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        for locked in [false,true] {
            let file = root.appendingPathComponent("画册 \(locked).pdf")
            var box = CGRect(x:0,y:0,width:240,height:480)
            let options = locked ? [kCGPDFContextUserPassword:"test",kCGPDFContextOwnerPassword:"owner"] as CFDictionary : nil
            let out = CGContext(file as CFURL,mediaBox:&box,options)!
            for gray:CGFloat in [0.1,0.5] {
                out.beginPDFPage(nil)
                out.setFillColor(gray:gray,alpha:1)
                out.fill(box)
                out.endPDFPage()
            }
            out.closePDF()
            if locked {
                precondition((try? Book(file)) == nil)
                continue
            }
            let book = try Book(file)
            precondition(book.count == 2)
            for thumb in [true,false] {
                var previous = -1
                for index in 0..<book.count {
                    let image = try Imaging.decode(book.page(index,thumb:thumb))
                    precondition(image.height == (thumb ? 180 : 2048) && image.width == image.height/2)
                    let corner = image.cropping(to:CGRect(x:2,y:2,width:1,height:1))!
                    let pixel = CGContext(data:nil,width:1,height:1,bitsPerComponent:8,bytesPerRow:1,
                                          space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0)!
                    pixel.draw(corner,in:CGRect(x:0,y:0,width:1,height:1))
                    let value = Int(pixel.data!.load(as:UInt8.self))
                    precondition(value < 240 && value > previous)
                    previous = value
                }
            }
        }
        print("PASS: PDF page order, edge coverage, thumbnails, encryption")
    }
}
