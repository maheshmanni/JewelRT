#!/usr/bin/env swift
// Generates JewelRT AppIcon.png — 1024×1024
// Polished-gold brilliant-cut diamond: each facet is individually shaded
// to simulate anisotropic metallic reflection (no flat gradients).

import AppKit
import CoreGraphics

let SZ: CGFloat = 1024
let CX: CGFloat = SZ / 2
let CY: CGFloat = SZ / 2

let bmp = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(SZ), pixelsHigh: Int(SZ),
    bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!

let ctx = NSGraphicsContext(bitmapImageRep: bmp)!
NSGraphicsContext.current = ctx
let gc = ctx.cgContext
gc.translateBy(x: 0, y: SZ); gc.scaleBy(x: 1, y: -1)

// ── Background: dark charcoal with warm-brown vignette ───────────────────────
let bgGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
    colors: [CGColor(red:0.16, green:0.12, blue:0.07, alpha:1),
             CGColor(red:0.04, green:0.03, blue:0.02, alpha:1)] as CFArray,
    locations: [0, 1])!
gc.drawRadialGradient(bgGrad,
    startCenter: CGPoint(x:CX, y:CY*0.80), startRadius: 0,
    endCenter:   CGPoint(x:CX, y:CY),      endRadius:   SZ*0.72,
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

// ── Geometry constants ────────────────────────────────────────────────────────
let dW: CGFloat = 520
let dH: CGFloat = 570

let topY    = CY - dH * 0.50    // table top
let girY    = CY - dH * 0.04    // girdle
let botY    = CY + dH * 0.50    // culet

let tHW: CGFloat = dW * 0.355   // table half-width
let gHW: CGFloat = dW * 0.500   // girdle half-width

// Named vertex positions (x relative to CX, y absolute)
let tL = CGPoint(x: CX - tHW, y: topY)
let tR = CGPoint(x: CX + tHW, y: topY)
let gL = CGPoint(x: CX - gHW, y: girY)
let gR = CGPoint(x: CX + gHW, y: girY)
let cu = CGPoint(x: CX,        y: botY)

// Crown inner points (where star facets meet the girdle)
let cIL = CGPoint(x: CX - dW*0.22, y: girY)
let cIR = CGPoint(x: CX + dW*0.22, y: girY)

// Crown mid points (halfway up crown, on the angled outer faces)
let cML = CGPoint(x: CX - dW*0.43, y: topY + (girY-topY)*0.52)
let cMR = CGPoint(x: CX + dW*0.43, y: topY + (girY-topY)*0.52)

// Crown centre top (table centre)
let tC = CGPoint(x: CX, y: topY)

// Pavilion inner points
let pIL = CGPoint(x: CX - dW*0.24, y: girY)
let pIR = CGPoint(x: CX + dW*0.24, y: girY)
let pML = CGPoint(x: CX - dW*0.13, y: girY + (botY-girY)*0.55)
let pMR = CGPoint(x: CX + dW*0.13, y: girY + (botY-girY)*0.55)

// ── Gold colour palette (simulate environment reflection angles) ──────────────
// Light source upper-left → facets facing upper-left are brightest.
// Metallic: no diffuse, only specular — so darks are very dark.
let hotWhite  = CGColor(red:1.00, green:0.99, blue:0.92, alpha:1)   // mirror spec
let goldBrt   = CGColor(red:1.00, green:0.90, blue:0.45, alpha:1)   // bright gold
let goldMid   = CGColor(red:0.90, green:0.74, blue:0.22, alpha:1)   // mid gold
let goldDark  = CGColor(red:0.55, green:0.40, blue:0.06, alpha:1)   // shadow gold
let goldDeep  = CGColor(red:0.28, green:0.20, blue:0.03, alpha:1)   // deep shadow
let goldWarm  = CGColor(red:0.80, green:0.62, blue:0.16, alpha:1)   // warm mid

// Helper: fill a polygon with a solid color
func fillPoly(_ pts: [CGPoint], _ color: CGColor) {
    let p = CGMutablePath()
    p.move(to: pts[0])
    for pt in pts.dropFirst() { p.addLine(to: pt) }
    p.closeSubpath()
    gc.setFillColor(color)
    gc.addPath(p); gc.fillPath()
}

// Helper: fill a polygon with a two-stop linear gradient (for subtle within-facet sheen)
func fillPolyGrad(_ pts: [CGPoint], _ c0: CGColor, _ c1: CGColor,
                  from s: CGPoint, to e: CGPoint) {
    let p = CGMutablePath()
    p.move(to: pts[0])
    for pt in pts.dropFirst() { p.addLine(to: pt) }
    p.closeSubpath()
    gc.saveGState()
    gc.addPath(p); gc.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [c0, c1] as CFArray, locations: [0, 1])!
    gc.drawLinearGradient(grad, start: s, end: e, options: [])
    gc.restoreGState()
}

// ── Table (top flat face) — brightest, near-mirror ───────────────────────────
fillPolyGrad([tL, tR, cIR, tC, cIL],
    hotWhite, goldBrt,
    from: tL, to: tR)

// ── Crown facets (left side — facing light) ───────────────────────────────────
// Left outer crown (upper-left, very bright)
fillPolyGrad([tL, gL, cML],
    goldBrt, goldMid,
    from: tL, to: gL)

// Left inner crown (slightly less lit)
fillPolyGrad([tL, cML, cIL],
    goldMid, goldBrt,
    from: cML, to: tL)

// Centre-left crown
fillPolyGrad([tC, cIL, cML, tL],
    goldBrt, goldMid,
    from: tL, to: cIL)

// ── Crown facets (right side — away from light, darker) ──────────────────────
// Right outer crown
fillPolyGrad([tR, cMR, gR],
    goldDark, goldMid,
    from: gR, to: tR)

// Right inner crown
fillPolyGrad([tR, cIR, cMR],
    goldMid, goldDark,
    from: tR, to: cMR)

// Centre-right crown
fillPolyGrad([tC, cMR, cIR, tR],
    goldMid, goldDark,
    from: tC, to: cIR)

// ── Pavilion facets ───────────────────────────────────────────────────────────
// Left outer pavilion (upper-left light hits it at angle — medium)
fillPolyGrad([gL, cu, pML, pIL],
    goldMid, goldDark,
    from: gL, to: cu)

// Left inner pavilion (TIR bounce from upper-right — warm midtone)
fillPolyGrad([pIL, pML, cu],
    goldWarm, goldDark,
    from: pIL, to: cu)

// Centre pavilion (deep shadow — facing straight down)
fillPolyGrad([cIL, pIL, pML, pMR, pIR, cIR],
    goldDeep, goldDark,
    from: CGPoint(x:CX, y:girY), to: CGPoint(x:CX, y:botY))

// Right inner pavilion (dim warm)
fillPolyGrad([pIR, cu, pMR],
    goldDark, goldWarm,
    from: pIR, to: cu)

// Right outer pavilion (shadow side)
fillPolyGrad([gR, pIR, pMR, cu],
    goldDeep, goldDark,
    from: gR, to: cu)

// ── Facet edge lines — dark separators for sharp metallic look ────────────────
gc.setLineWidth(2.0)
func strokeLine(_ a: CGPoint, _ b: CGPoint, alpha: CGFloat = 0.55) {
    gc.setStrokeColor(CGColor(red:0.15, green:0.10, blue:0.02, alpha:alpha))
    gc.move(to:a); gc.addLine(to:b); gc.strokePath()
}
func brightLine(_ a: CGPoint, _ b: CGPoint, alpha: CGFloat = 0.45) {
    gc.setStrokeColor(CGColor(red:1, green:0.95, blue:0.70, alpha:alpha))
    gc.setLineWidth(1.5)
    gc.move(to:a); gc.addLine(to:b); gc.strokePath()
    gc.setLineWidth(2.0)
}

// Outline
let outline = CGMutablePath()
outline.move(to: tL)
outline.addLine(to: tR)
outline.addLine(to: gR)
outline.addLine(to: cu)
outline.addLine(to: gL)
outline.closeSubpath()

// Internal edges
strokeLine(tL, gL)
strokeLine(tR, gR)
strokeLine(tL, cIL); strokeLine(tR, cIR)
strokeLine(tC, cIL); strokeLine(tC, cIR)
strokeLine(cML, tL); strokeLine(cML, gL); strokeLine(cML, cIL)
strokeLine(cMR, tR); strokeLine(cMR, gR); strokeLine(cMR, cIR)
strokeLine(tC, cML); strokeLine(tC, cMR)
strokeLine(gL, cu);  strokeLine(gR, cu)
strokeLine(pIL, cu); strokeLine(pIR, cu)
strokeLine(pML, cu); strokeLine(pMR, cu)
strokeLine(pIL, pML); strokeLine(pIR, pMR)
strokeLine(pML, pMR)
strokeLine(cIL, pIL); strokeLine(cIR, pIR)
// Girdle
strokeLine(gL, cIL, alpha:0.35); strokeLine(gR, cIR, alpha:0.35)

// Bright edge highlights on lit faces
brightLine(tL, tR, alpha:0.80)   // table top edge
brightLine(tL, gL, alpha:0.50)   // left outer crown edge
brightLine(tL, cML, alpha:0.35)

// ── Hot specular spot — upper-left table corner ───────────────────────────────
gc.saveGState()
let specPt = CGPoint(x: CX - tHW*0.55, y: topY + 18)
let specGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
    colors: [CGColor(red:1,green:1,blue:0.96,alpha:0.95),
             CGColor(red:1,green:0.95,blue:0.70,alpha:0.0)] as CFArray,
    locations: [0, 1])!
gc.drawRadialGradient(specGrad,
    startCenter: specPt, startRadius: 0,
    endCenter:   specPt, endRadius: 95,
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
gc.restoreGState()

// Secondary softer spec on right pavilion (bounce light)
gc.saveGState()
let spec2 = CGPoint(x: CX + gHW*0.55, y: girY + (botY-girY)*0.32)
let spec2Grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
    colors: [CGColor(red:0.85,green:0.70,blue:0.30,alpha:0.50),
             CGColor(red:0.85,green:0.70,blue:0.30,alpha:0.0)] as CFArray,
    locations: [0, 1])!
gc.drawRadialGradient(spec2Grad,
    startCenter: spec2, startRadius: 0,
    endCenter:   spec2, endRadius: 70,
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
gc.restoreGState()

// ── Outline glow ──────────────────────────────────────────────────────────────
gc.saveGState()
gc.setShadow(offset:.zero, blur:36,
             color: CGColor(red:1.0,green:0.80,blue:0.28,alpha:0.85))
gc.setStrokeColor(CGColor(red:1.0,green:0.92,blue:0.54,alpha:0.92))
gc.setLineWidth(4.5)
gc.addPath(outline); gc.strokePath()
gc.restoreGState()

// ── 4-point star sparkles ─────────────────────────────────────────────────────
func sparkle(_ x: CGFloat, _ y: CGFloat, size s: CGFloat, alpha a: CGFloat) {
    gc.saveGState()
    gc.setShadow(offset:.zero, blur:s*2.2,
                 color: CGColor(red:1,green:0.93,blue:0.65,alpha:a*0.9))
    gc.setFillColor(CGColor(red:1, green:0.97, blue:0.86, alpha:a))
    let vp = CGMutablePath()
    vp.addEllipse(in: CGRect(x:x-s*0.06, y:y-s,    width:s*0.12, height:s*2))
    vp.addEllipse(in: CGRect(x:x-s,      y:y-s*0.06, width:s*2,  height:s*0.12))
    gc.addPath(vp); gc.fillPath()
    gc.saveGState()
    gc.translateBy(x:x, y:y); gc.rotate(by:.pi/4)
    let dp = CGMutablePath()
    dp.addEllipse(in: CGRect(x:-s*0.04, y:-s*0.60, width:s*0.08, height:s*1.20))
    dp.addEllipse(in: CGRect(x:-s*0.60, y:-s*0.04, width:s*1.20, height:s*0.08))
    gc.addPath(dp); gc.fillPath()
    gc.restoreGState()
    gc.restoreGState()
}

sparkle(175, 188, size:50, alpha:0.96)
sparkle(844, 222, size:36, alpha:0.82)
sparkle(860, 800, size:28, alpha:0.66)
sparkle(148, 835, size:22, alpha:0.62)
sparkle(512, 120, size:19, alpha:0.55)
sparkle(928, 520, size:15, alpha:0.45)
sparkle(100, 500, size:13, alpha:0.38)

// Small glints
for (gx,gy,gr): (CGFloat,CGFloat,CGFloat) in [
    (285,112,5),(748,148,5),(908,355,4),(58,358,4),
    (946,658,4),(308,946,5),(695,928,4),(74,668,4),
    (400,80,3),(630,965,3)] {
    gc.saveGState()
    gc.setShadow(offset:.zero, blur:10,
                 color:CGColor(red:1,green:0.88,blue:0.55,alpha:0.78))
    gc.setFillColor(CGColor(red:1,green:0.96,blue:0.80,alpha:0.88))
    gc.fillEllipse(in: CGRect(x:gx-gr, y:gy-gr, width:gr*2, height:gr*2))
    gc.restoreGState()
}

// ── Write PNG ──────────────────────────────────────────────────────────────────
let outPath = "/Users/maheshmanni/Documents/Likya/JewelRT/JewelRT/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
let png = bmp.representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: outPath))
print("✅  AppIcon.png written → \(outPath)")
