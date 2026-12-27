import AppKit
let destination = URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL
var rect = CGRect(x: 0, y: 0, width: 18, height: 18)
let pdf = CGContext(destination, mediaBox: &rect, nil)!
pdf.beginPDFPage(nil)
let text = NSAttributedString(string: "睡", attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold)])
pdf.textPosition = CGPoint(x: 1, y: 3.5)
CTLineDraw(CTLineCreateWithAttributedString(text), pdf)
pdf.endPDFPage()
pdf.closePDF()
