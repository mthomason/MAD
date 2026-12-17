// Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
//
// pdf_raster.swift -- rasterize selected pages of a PDF with PDFKit at fixed
// settings for independent benchmark verification (outside timed intervals).
// Writes one PNG per requested page and prints one JSON object with the page
// count, fixed render settings and each rendered page's raw RGBA SHA-256.
//
// Usage:
//   pdf_raster FILE.pdf OUTDIR [--scale 2.0] [--pages all|0,2,5]

import Foundation
import PDFKit
import CoreGraphics
import ImageIO
import CommonCrypto

struct Options {
	var input: String = ""
	var output: String = ""
	var scale: CGFloat = 2.0
	var pages: [Int]? = nil
}

func fail(_ message: String) -> Never {
	fputs("pdf_raster: \(message)\n", stderr)
	exit(1)
}

var options = Options()
var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.count < 2 { fail("usage: pdf_raster FILE.pdf OUTDIR [--scale N] [--pages all|0,2]") }
options.input = arguments.removeFirst()
options.output = arguments.removeFirst()
while !arguments.isEmpty {
	let flag = arguments.removeFirst()
	if flag == "--scale", !arguments.isEmpty, let scale = Double(arguments.removeFirst()), scale > 0.0 {
		options.scale = CGFloat(scale)
	} else if flag == "--pages", !arguments.isEmpty {
		let value = arguments.removeFirst()
		if value != "all" {
			options.pages = value.split(separator: ",").compactMap { Int($0) }
			if options.pages?.isEmpty ?? true { fail("--pages needs a comma-separated list or all") }
		}
	} else {
		fail("unknown argument \(flag)")
	}
}

guard let document = PDFDocument(url: URL(fileURLWithPath: options.input)) else {
	fail("unreadable PDF \(options.input)")
}
let pageCount = document.pageCount
if pageCount <= 0 { fail("PDF has no pages") }
let indices: [Int]
if let requested = options.pages {
	for index in requested where index < 0 || index >= pageCount {
		fail("page index \(index) is outside 0..<\(pageCount)")
	}
	indices = requested
} else {
	indices = Array(0..<pageCount)
}

let manager = FileManager.default
try? manager.createDirectory(atPath: options.output, withIntermediateDirectories: true, attributes: nil)

func sha256Hex(_ data: Data) -> String {
	// CryptoKit is not available on older deployment targets; use CommonCrypto.
	let length = Int(CC_SHA256_DIGEST_LENGTH)
	var digest = [UInt8](repeating: 0, count: length)
	data.withUnsafeBytes { buffer in
		_ = CC_SHA256(buffer.baseAddress, CC_LONG(data.count), &digest)
	}
	return digest.map { String(format: "%02x", $0) }.joined()
}

var renderedPages: [[String: Any]] = []
var widthPxOut = 0
var heightPxOut = 0
var mediaWidth: Double = 0
var mediaHeight: Double = 0
for index in indices {
	guard let page = document.page(at: index) else { fail("page \(index) unavailable") }
	let bounds = page.bounds(for: .mediaBox)
	let widthPx = Int((bounds.width * options.scale).rounded())
	let heightPx = Int((bounds.height * options.scale).rounded())
	if widthPx <= 0 || heightPx <= 0 { fail("page \(index) has invalid bounds") }
	if widthPxOut == 0 {
		widthPxOut = widthPx
		heightPxOut = heightPx
		mediaWidth = Double(bounds.width)
		mediaHeight = Double(bounds.height)
	}
	let colorSpace = CGColorSpaceCreateDeviceRGB()
	guard let context = CGContext(data: nil, width: widthPx, height: heightPx,
								  bitsPerComponent: 8, bytesPerRow: widthPx * 4,
								  space: colorSpace,
								  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
		fail("could not create bitmap context for page \(index)")
	}
	context.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
	context.fill(CGRect(x: 0, y: 0, width: widthPx, height: heightPx))
	// PDF page space is y-up; the bitmap context is y-up as well.  Scale to the
	// fixed pixel size and translate the media box origin to (0, 0).
	context.scaleBy(x: options.scale, y: options.scale)
	context.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
	page.draw(with: .mediaBox, to: context)
	guard let image = context.makeImage() else { fail("could not snapshot page \(index)") }
	let rgba = Data(bytes: context.data!, count: widthPx * heightPx * 4)
	let pngPath = (options.output as NSString).appendingPathComponent(String(format: "page-%03d.png", index))
	let pngURL = URL(fileURLWithPath: pngPath)
	guard let destination = CGImageDestinationCreateWithURL(pngURL as CFURL, "public.png" as CFString, 1, nil) else {
		fail("could not create PNG destination for page \(index)")
	}
	CGImageDestinationAddImage(destination, image, nil)
	if !CGImageDestinationFinalize(destination) { fail("could not write PNG for page \(index)") }
	let rgbaPath = (options.output as NSString).appendingPathComponent(String(format: "page-%03d.rgba", index))
	do {
		try rgba.write(to: URL(fileURLWithPath: rgbaPath), options: .atomic)
	} catch {
		fail("could not write raw pixels for page \(index): \(error)")
	}
	renderedPages.append([
		"index": index,
		"width": widthPx,
		"height": heightPx,
		"sha256": sha256Hex(rgba),
		"png": pngPath,
		"rgba": rgbaPath,
	])
}
let output: [String: Any] = [
	"page_count": pageCount,
	"scale": Double(options.scale),
	"media_width": mediaWidth,
	"media_height": mediaHeight,
	"width_px": widthPxOut,
	"height_px": heightPxOut,
	"pages": renderedPages,
]
let data = try JSONSerialization.data(withJSONObject: output, options: [])
FileHandle.standardOutput.write(data)
FileHandle.standardOutput.write(Data([0x0A]))
