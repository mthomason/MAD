// Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
//
// pdf_oracle.swift -- a small PDFKit text extractor used only by benchmark
// validation, outside the timed measurements.  Prints one JSON object:
//   {"page_count": N, "pages": ["page one text", ...]}
// Exit status 0 on a readable PDF, 1 on an unreadable one.

import Foundation
import PDFKit

if CommandLine.arguments.count != 2 {
	fputs("usage: pdf_oracle FILE.pdf\n", stderr)
	exit(2)
}
let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let document = PDFDocument(url: url) else {
	fputs("pdf_oracle: unreadable PDF\n", stderr)
	exit(1)
}
var pages: [String] = []
pages.reserveCapacity(document.pageCount)
for index in 0..<document.pageCount {
	guard let page = document.page(at: index) else {
		fputs("pdf_oracle: page \(index) is unavailable\n", stderr)
		exit(1)
	}
	pages.append(page.string ?? "")
}
let output: [String: Any] = ["page_count": document.pageCount, "pages": pages]
let data = try JSONSerialization.data(withJSONObject: output, options: [])
FileHandle.standardOutput.write(data)
FileHandle.standardOutput.write(Data([0x0A]))
