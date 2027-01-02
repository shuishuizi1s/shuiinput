import AppKit

let destination = URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL
var rect = CGRect(x: 0, y: 0, width: 22, height: 16)
let pdf = CGContext(destination, mediaBox: &rect, nil)!
pdf.beginPDFPage(nil)

let badgeRect = CGRect(x: 0.5, y: 0.5, width: 21, height: 15)
let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: 3.6, cornerHeight: 3.6, transform: nil)

let font = NSFont.systemFont(ofSize: 11.8, weight: .semibold)
let text = NSAttributedString(string: "睡", attributes: [.font: font])
let line = CTLineCreateWithAttributedString(text)
let glyphPath = CGMutablePath()
for run in CTLineGetGlyphRuns(line) as! [CTRun] {
  let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
  let count = CTRunGetGlyphCount(run)
  var glyphs = [CGGlyph](repeating: 0, count: count)
  var positions = [CGPoint](repeating: .zero, count: count)
  CTRunGetGlyphs(run, CFRangeMake(0, count), &glyphs)
  CTRunGetPositions(run, CFRangeMake(0, count), &positions)
  for i in 0..<count {
    if let path = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) {
      let shift = CGAffineTransform(translationX: positions[i].x, y: positions[i].y)
      glyphPath.addPath(path, transform: shift)
    }
  }
}

let box = glyphPath.boundingBoxOfPath
var center = CGAffineTransform(
  translationX: badgeRect.midX - box.midX,
  y: badgeRect.midY - box.midY)
let cutout = badgePath.subtracting(glyphPath.copy(using: &center)!, using: .winding)

pdf.setFillColor(NSColor.black.cgColor)
pdf.addPath(cutout)
pdf.fillPath()

pdf.endPDFPage()
pdf.closePDF()
