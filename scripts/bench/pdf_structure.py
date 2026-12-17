#!/usr/bin/env python3
# Copyright © 2026 Michael Thomason. SPDX-License-Identifier: MIT
"""Limited structural inspector for the benchmark's generated PDFs.

This is deliberately not a general PDF parser.  It reads the classic-xref
PDF 1.4 files the Cairo exporter writes for the known synthetic fixtures
(`mad export --format pdf --deterministic`), resolves the page tree, page
resources and nested Form XObjects, and counts actual image draw operations in
the decoded content streams.  It reports embedded image resources, soft masks
and stencil masks separately from primary visible placements, and decodes the
image XObjects to identify their pixel contents.

Unsupported structures (xref streams, compressed object streams, filters other
than FlateDecode, inline images, shading/pattern image paint, unsupported
colour spaces or bit depths, malformed streams) raise `PdfStructureError`.  It
never silently accepts a structure it cannot account for.

Standard library only; safe to run with `python3 -I`.
"""

import hashlib
import re
import zlib


class PdfStructureError(RuntimeError):
	"""The file is malformed or uses a structure this limited inspector does not support."""


_WHITESPACE = b"\x00\t\n\x0c\r "
_DELIMITERS = b"()<>[]{}/%"
_NUMBER_RE = re.compile(rb"[+-]?(?:\d+\.\d*|\.\d+|\d+)(?:[eE][+-]?\d+)?")
_INTEGER_RE = re.compile(rb"^[+-]?\d+$")


class PdfRef:
	__slots__ = ("number", "generation")

	def __init__(self, number, generation):
		self.number = int(number)
		self.generation = int(generation)

	def __repr__(self):
		return f"PdfRef({self.number}, {self.generation})"

	def __eq__(self, other):
		return isinstance(other, PdfRef) and self.number == other.number and self.generation == other.generation

	def __hash__(self):
		return hash((self.number, self.generation))


class PdfStream:
	__slots__ = ("dictionary", "raw", "object_number")

	def __init__(self, dictionary, raw, object_number=None):
		self.dictionary = dictionary
		self.raw = raw
		self.object_number = object_number

	def __repr__(self):
		return f"PdfStream({self.dictionary!r}, {len(self.raw)} bytes)"


class _Lexer:
	def __init__(self, data, position=0):
		self.data = data
		self.position = position

	def skip_space(self):
		data = self.data
		length = len(data)
		pos = self.position
		while pos < length:
			byte = data[pos]
			if byte in _WHITESPACE:
				pos += 1
				continue
			if byte == 0x25:  # %
				newline = data.find(b"\n", pos)
				if newline < 0:
					pos = length
				else:
					pos = newline + 1
				continue
			break
		self.position = pos

	def peek(self):
		self.skip_space()
		if self.position >= len(self.data):
			return b""
		return self.data[self.position:self.position + 1]

	def read_regular(self):
		self.skip_space()
		data = self.data
		start = self.position
		pos = start
		length = len(data)
		while pos < length and data[pos] not in _WHITESPACE and data[pos] not in _DELIMITERS:
			pos += 1
		self.position = pos
		return data[start:pos]

	def read_name(self):
		data = self.data
		if self.position >= len(data) or data[self.position] != 0x2F:
			raise PdfStructureError("expected a PDF name")
		self.position += 1
		out = bytearray()
		length = len(data)
		while self.position < length:
			byte = data[self.position]
			if byte in _WHITESPACE or byte in _DELIMITERS:
				break
			if byte == 0x23 and self.position + 2 < length:
				try:
					out.append(int(data[self.position + 1:self.position + 3].decode("ascii"), 16))
				except ValueError as error:
					raise PdfStructureError("invalid # escape in PDF name") from error
				self.position += 3
				continue
			out.append(byte)
			self.position += 1
		return "/" + out.decode("latin-1")

	def read_literal_string(self):
		data = self.data
		assert data[self.position] == 0x28  # (
		self.position += 1
		out = bytearray()
		depth = 1
		length = len(data)
		while self.position < length:
			byte = data[self.position]
			self.position += 1
			if byte == 0x5C:  # backslash
				if self.position >= length:
					raise PdfStructureError("unterminated escape in literal string")
				escaped = data[self.position]
				self.position += 1
				if escaped in b"nrtbf":
					out.append({0x6E: 10, 0x72: 13, 0x74: 9, 0x62: 8, 0x66: 12}[escaped])
				elif escaped in (0x28, 0x29, 0x5C):
					out.append(escaped)
				elif escaped == 0x0D:
					if self.position < length and data[self.position] == 0x0A:
						self.position += 1
				elif escaped == 0x0A:
					pass
				elif 0x30 <= escaped <= 0x37:
					digits = bytes([escaped])
					for _ in range(2):
						if self.position < length and 0x30 <= data[self.position] <= 0x37:
							digits += bytes([data[self.position]])
							self.position += 1
						else:
							break
					out.append(int(digits, 8) & 0xFF)
				else:
					out.append(escaped)
				continue
			if byte == 0x28:
				depth += 1
				out.append(byte)
				continue
			if byte == 0x29:
				depth -= 1
				if depth == 0:
					return bytes(out)
				out.append(byte)
				continue
			out.append(byte)
		raise PdfStructureError("unterminated literal string")

	def read_hex_string(self):
		data = self.data
		assert data[self.position] == 0x3C and data[self.position:self.position + 2] != b"<<"
		self.position += 1
		digits = bytearray()
		while self.position < len(data):
			byte = data[self.position]
			self.position += 1
			if byte == 0x3E:
				break
			if byte in _WHITESPACE:
				continue
			if byte not in b"0123456789abcdefABCDEF":
				raise PdfStructureError("invalid hex string")
			digits.append(byte)
		else:
			raise PdfStructureError("unterminated hex string")
		if len(digits) % 2:
			digits.append(0x30)
		try:
			return bytes.fromhex(digits.decode("ascii"))
		except ValueError as error:
			raise PdfStructureError("invalid hex string") from error

	def parse_number_bytes(self):
		self.skip_space()
		match = _NUMBER_RE.match(self.data, self.position)
		if match is None:
			raise PdfStructureError("expected a number")
		raw = match.group(0)
		self.position = match.end()
		if _INTEGER_RE.match(raw):
			return int(raw)
		try:
			return float(raw)
		except ValueError as error:
			raise PdfStructureError("invalid number") from error


class _ObjectParser(_Lexer):
	def parse_value(self, allow_ref=True, depth=0):
		if depth > 64:
			raise PdfStructureError("object nesting is too deep")
		self.skip_space()
		if self.position >= len(self.data):
			raise PdfStructureError("unexpected end of file")
		byte = self.data[self.position]
		if byte == 0x2F:  # /
			return self.read_name()
		if byte == 0x28:  # (
			return self.read_literal_string()
		if byte == 0x5B:  # [
			self.position += 1
			items = []
			while True:
				self.skip_space()
				if self.position >= len(self.data):
					raise PdfStructureError("unterminated array")
				if self.data[self.position] == 0x5D:  # ]
					self.position += 1
					return items
				items.append(self.parse_value(allow_ref=allow_ref, depth=depth + 1))
		if byte == 0x3C:  # <
			if self.data[self.position:self.position + 2] == b"<<":
				self.position += 2
				result = {}
				while True:
					self.skip_space()
					if self.position >= len(self.data):
						raise PdfStructureError("unterminated dictionary")
					if self.data[self.position:self.position + 2] == b">>":
						self.position += 2
						return result
					if self.data[self.position] != 0x2F:
						raise PdfStructureError("dictionary key is not a name")
					key = self.read_name()
					value = self.parse_value(allow_ref=allow_ref, depth=depth + 1)
					result[key] = value
			return self.read_hex_string()
		if byte in b"+-.0123456789":
			value = self.parse_number_bytes()
			end_of_number = self.position
			if allow_ref and isinstance(value, int):
				self.skip_space()
				if self.position < len(self.data) and self.data[self.position] in b"+-0123456789":
					try:
						second = self.parse_number_bytes()
					except PdfStructureError:
						second = None
					if isinstance(second, int):
						self.skip_space()
						if self.data[self.position:self.position + 1] == b"R" and (
							self.position + 1 >= len(self.data)
							or self.data[self.position + 1] in _WHITESPACE + _DELIMITERS
						):
							self.position += 1
							return PdfRef(value, second)
				self.position = end_of_number
			return value
		token = self.read_regular()
		if token == b"true":
			return True
		if token == b"false":
			return False
		if token == b"null":
			return None
		raise PdfStructureError(f"unsupported PDF object token {token!r}")


def _matrix_multiply(first, second):
	a1, b1, c1, d1, e1, f1 = first
	a2, b2, c2, d2, e2, f2 = second
	return [
		a1 * a2 + b1 * c2,
		a1 * b2 + b1 * d2,
		c1 * a2 + d1 * c2,
		c1 * b2 + d1 * d2,
		e1 * a2 + f1 * c2 + e2,
		e1 * b2 + f1 * d2 + f2,
	]


def _transform_point(matrix, x, y):
	a, b, c, d, e, f = matrix
	return (a * x + c * y + e, b * x + d * y + f)


class PdfDocument:
	def __init__(self, data):
		if not isinstance(data, (bytes, bytearray)):
			raise PdfStructureError("PDF data must be bytes")
		self.data = bytes(data)
		self.objects = {}
		self.streams = {}
		self.xref = {}
		self.trailer = {}
		self._parse_xref()

	def _parse_xref(self):
		data = self.data
		if not data.startswith(b"%PDF-1."):
			raise PdfStructureError("not a PDF 1.x file")
		startxref = data.rfind(b"startxref")
		if startxref < 0:
			raise PdfStructureError("missing startxref")
		match = re.match(rb"startxref\s+(\d+)\s+%%EOF", data[startxref:])
		if match is None:
			raise PdfStructureError("malformed startxref marker")
		offset = int(match.group(1))
		if offset < 0 or offset >= len(data) or not data[offset:offset + 4] == b"xref":
			if data[offset:offset + 1].isdigit():
				raise PdfStructureError("xref streams are unsupported")
			raise PdfStructureError("startxref does not point to a classic xref table")
		pos = offset + 4
		xref = {}
		while True:
			while pos < len(data) and data[pos] in _WHITESPACE:
				pos += 1
			if data[pos:pos + 7] == b"trailer":
				pos += 7
				break
			line_end = data.find(b"\n", pos)
			if line_end < 0:
				raise PdfStructureError("unterminated xref subsection header")
			header = data[pos:line_end].strip().split()
			if len(header) != 2 or not all(item.isdigit() for item in header):
				raise PdfStructureError(f"unsupported xref subsection header {data[pos:line_end]!r}")
			start, count = int(header[0]), int(header[1])
			pos = line_end + 1
			for index in range(count):
				entry = data[pos:pos + 20]
				if len(entry) < 18:
					raise PdfStructureError("truncated xref entry")
				fields = entry.split()
				if len(fields) != 3 or fields[2] not in (b"n", b"f"):
					raise PdfStructureError(f"malformed xref entry {entry!r}")
				try:
					entry_offset = int(fields[0])
					generation = int(fields[1])
				except ValueError as error:
					raise PdfStructureError(f"malformed xref entry {entry!r}") from error
				number = start + index
				if fields[2] == b"n":
					if entry_offset <= 0 or entry_offset >= len(data):
						raise PdfStructureError(f"object {number} has an invalid xref offset")
					xref[number] = (entry_offset, generation)
				pos += 20
		trailer_parser = _ObjectParser(data, pos)
		trailer = trailer_parser.parse_value(allow_ref=True)
		if not isinstance(trailer, dict):
			raise PdfStructureError("trailer is not a dictionary")
		if "/Encrypt" in trailer:
			raise PdfStructureError("encrypted PDFs are unsupported")
		if "/Prev" in trailer:
			raise PdfStructureError("incremental PDF updates are unsupported")
		if "/XRefStm" in trailer:
			raise PdfStructureError("hybrid xref streams are unsupported")
		if "/Root" not in trailer:
			raise PdfStructureError("trailer lacks /Root")
		self.xref = xref
		self.trailer = trailer

	def get_object(self, reference):
		if isinstance(reference, int):
			reference = PdfRef(reference, 0)
		if not isinstance(reference, PdfRef):
			raise PdfStructureError("expected an indirect reference")
		if reference.number in self.objects:
			return self.objects[reference.number]
		entry = self.xref.get(reference.number)
		if entry is None:
			raise PdfStructureError(f"reference to missing object {reference.number}")
		offset, generation = entry
		if generation != reference.generation:
			raise PdfStructureError(f"object {reference.number} generation mismatch")
		if self.data[offset:offset + 1] == b"":
			raise PdfStructureError("object offset is past the end of the file")
		parser = _ObjectParser(self.data, offset)
		number = parser.parse_number_bytes()
		object_generation = parser.parse_number_bytes()
		if number != reference.number or object_generation != reference.generation:
			raise PdfStructureError(f"object header {number} {object_generation} does not match xref {reference.number}")
		keyword = parser.read_regular()
		if keyword != b"obj":
			raise PdfStructureError(f"object {number} does not start with obj")
		value = parser.parse_value(allow_ref=True)
		parser.skip_space()
		if parser.data[parser.position:parser.position + 6] == b"stream":
			if not isinstance(value, dict):
				raise PdfStructureError("stream has no dictionary")
			parser.position += 6
			if parser.data[parser.position:parser.position + 2] == b"\r\n":
				parser.position += 2
			elif parser.data[parser.position:parser.position + 1] in (b"\n", b"\r"):
				parser.position += 1
			else:
				raise PdfStructureError("stream keyword is not followed by an end of line")
			length_value = self.resolve(value.get("/Length"))
			if not isinstance(length_value, int) or length_value < 0:
				raise PdfStructureError("stream /Length is not a non-negative integer")
			start = parser.position
			end = start + length_value
			if end > len(parser.data):
				raise PdfStructureError("stream data is truncated")
			raw = parser.data[start:end]
			parser.position = end
			if parser.data[parser.position:parser.position + 2] == b"\r\n":
				parser.position += 2
			elif parser.data[parser.position:parser.position + 1] in (b"\n", b"\r"):
				parser.position += 1
			if parser.data[parser.position:parser.position + 9] != b"endstream":
				raise PdfStructureError("stream is not terminated by endstream")
			parser.position += 9
			parser.skip_space()
			if parser.data[parser.position:parser.position + 6] != b"endobj":
				raise PdfStructureError("stream object is not terminated by endobj")
			stream = PdfStream(value, raw, number)
			self.objects[number] = stream
			return stream
		parser.skip_space()
		if parser.data[parser.position:parser.position + 6] != b"endobj":
			raise PdfStructureError(f"object {number} is not terminated by endobj")
		self.objects[number] = value
		return value

	def resolve(self, value, depth=0):
		while isinstance(value, PdfRef):
			if depth > 32:
				raise PdfStructureError("reference chain is too deep")
			value = self.get_object(value)
			depth += 1
		return value

	def decode_stream(self, stream):
		if not isinstance(stream, PdfStream):
			raise PdfStructureError("expected a stream object")
		if stream.object_number in self.streams:
			return self.streams[stream.object_number]
		dictionary = stream.dictionary
		filter_value = self.resolve(dictionary.get("/Filter"))
		filters = []
		if filter_value is not None:
			if isinstance(filter_value, str):
				filters = [filter_value]
			elif isinstance(filter_value, list):
				filters = filter_value
			else:
				raise PdfStructureError("invalid /Filter value")
		if "/DecodeParms" in dictionary:
			parms = self.resolve(dictionary.get("/DecodeParms"))
			if parms not in (None, []):
				raise PdfStructureError("stream /DecodeParms are unsupported")
		data = stream.raw
		for name in filters:
			if name not in ("/FlateDecode", "/Fl"):
				raise PdfStructureError(f"unsupported stream filter {name}")
			try:
				data = zlib.decompress(data)
			except zlib.error as error:
				raise PdfStructureError(f"FlateDecode failed: {error}") from error
		self.streams[stream.object_number] = data
		return data

	def _inherited(self, inherited, key, node):
		if key in node:
			return node[key]
		return inherited.get(key)

	def page_list(self):
		root = self.resolve(self.trailer["/Root"])
		if not isinstance(root, dict) or self.resolve(root.get("/Type")) != "/Catalog":
			raise PdfStructureError("trailer /Root is not a Catalog")
		pages_root = self.resolve(root.get("/Pages"))
		if not isinstance(pages_root, dict):
			raise PdfStructureError("Catalog has no /Pages dictionary")
		pages = []
		seen = set()

		def walk(node, inherited, node_id):
			if node_id is not None:
				if node_id in seen:
					raise PdfStructureError("page tree contains a cycle")
				seen.add(node_id)
			kind = self.resolve(node.get("/Type"))
			if kind == "/Pages":
				kids = self.resolve(node.get("/Kids"))
				if not isinstance(kids, list):
					raise PdfStructureError("/Pages node has no /Kids array")
				child_inherited = dict(inherited)
				for key in ("/Resources", "/MediaBox", "/CropBox", "/Rotate"):
					if key in node:
						child_inherited[key] = node[key]
				descendants = 0
				for kid in kids:
					resolved_kid = self.resolve(kid)
					if not isinstance(resolved_kid, dict):
						raise PdfStructureError("page tree kid is not a dictionary")
					descendants += walk(resolved_kid, child_inherited, kid.number if isinstance(kid, PdfRef) else None)
				count = self.resolve(node.get("/Count"))
				if not isinstance(count, int) or count != descendants:
					raise PdfStructureError("/Pages /Count disagrees with its descendant pages")
				return descendants
			if kind != "/Page":
				raise PdfStructureError(f"unsupported page tree node type {kind!r}")
			record = {
				"dictionary": node,
				"resources": self.resolve(self._inherited(inherited, "/Resources", node)),
				"media_box": self.resolve(self._inherited(inherited, "/MediaBox", node)),
				"rotate": self.resolve(self._inherited(inherited, "/Rotate", node)) or 0,
				"object": node_id,
			}
			pages.append(record)
			return 1

		root_ref = root.get("/Pages")
		root_count = walk(pages_root, {}, root_ref.number if isinstance(root_ref, PdfRef) else None)
		if root_count != len(pages):
			raise PdfStructureError("page tree walk did not yield the declared page count")
		return pages

	def image_objects(self):
		"""Returns every image XObject in the file, classified and decoded."""
		images = {}
		for number in sorted(self.xref):
			try:
				value = self.get_object(number)
			except PdfStructureError:
				raise
			if isinstance(value, PdfStream):
				subtype = self.resolve(value.dictionary.get("/Subtype"))
				if subtype == "/Image":
					images[number] = self._image_info(number, value)
		mask_numbers = set()
		for number, info in images.items():
			if info["image_mask"]:
				mask_numbers.add(number)
			smask = info["smask"]
			if smask is not None:
				if smask not in images:
					raise PdfStructureError(f"image {number} /SMask {smask} is not an image XObject")
				mask_numbers.add(smask)
			if info["explicit_mask"] is not None:
				raise PdfStructureError(f"image {number} uses an explicit /Mask array, which is unsupported here")
		for number in mask_numbers:
			images[number]["primary"] = False
		for number, info in images.items():
			if number not in mask_numbers:
				info["primary"] = True
		for number, info in images.items():
			if info["primary"]:
				primary = self.decode_stream(self.get_object(number))
				expected = info["width"] * info["height"] * info["components"]
				if len(primary) != expected:
					raise PdfStructureError(
						f"image {number} decoded to {len(primary)} bytes, expected {expected}")
				digest_input = bytearray()
				digest_input += f"{info['width']}x{info['height']}:{info['colorspace']}:{info['bits_per_component']}:".encode("ascii")
				digest_input += primary
				smask_number = info["smask"]
				if smask_number is not None:
					mask_info = images[smask_number]
					if mask_info["colorspace"] != "/DeviceGray" or mask_info["bits_per_component"] != 8:
						raise PdfStructureError(f"soft mask {smask_number} has an unsupported format")
					mask_data = self.decode_stream(self.get_object(smask_number))
					if len(mask_data) != mask_info["width"] * mask_info["height"]:
						raise PdfStructureError(f"soft mask {smask_number} decoded length is wrong")
					digest_input += f":smask:{mask_info['width']}x{mask_info['height']}:".encode("ascii")
					digest_input += mask_data
				info["content_sha256"] = hashlib.sha256(digest_input).hexdigest()
				info["decoded_bytes"] = expected
				info["smask_sha256"] = (
					hashlib.sha256(self.decode_stream(self.get_object(smask_number))).hexdigest()
					if smask_number is not None else None)
		return images

	def _image_info(self, number, stream):
		dictionary = stream.dictionary
		width = self.resolve(dictionary.get("/Width"))
		height = self.resolve(dictionary.get("/Height"))
		bpc = self.resolve(dictionary.get("/BitsPerComponent"))
		image_mask = self.resolve(dictionary.get("/ImageMask")) is True
		if not isinstance(width, int) or width <= 0 or not isinstance(height, int) or height <= 0:
			raise PdfStructureError(f"image {number} has invalid dimensions")
		colorspace = self.resolve(dictionary.get("/ColorSpace"))
		if image_mask:
			if bpc not in (1, None):
				raise PdfStructureError(f"stencil mask {number} has unsupported bit depth {bpc}")
			if colorspace not in (None, "/DeviceGray"):
				raise PdfStructureError(f"stencil mask {number} has an unsupported colour space")
			components = 1
			colorspace_token = "/DeviceGray"
			bpc_value = 1
		else:
			if bpc != 8:
				raise PdfStructureError(f"image {number} bit depth {bpc!r} is unsupported")
			bpc_value = bpc
			if colorspace == "/DeviceRGB":
				components = 3
			elif colorspace == "/DeviceGray":
				components = 1
			else:
				raise PdfStructureError(f"image {number} colour space {colorspace!r} is unsupported")
			colorspace_token = colorspace
		smask_ref = dictionary.get("/SMask")
		smask = None
		if smask_ref is not None:
			if not isinstance(smask_ref, PdfRef):
				raise PdfStructureError(f"image {number} /SMask is not an indirect reference")
			smask = smask_ref.number
		mask = dictionary.get("/Mask")
		explicit_mask = self.resolve(mask) if mask is not None and not isinstance(mask, PdfRef) else None
		if isinstance(mask, PdfRef):
			# A /Mask referencing another image is a stencil mask over this image;
			# not used by the Cairo fixture and unsupported here.
			explicit_mask = f"ref:{mask.number}"
		return {
			"object": number,
			"width": width,
			"height": height,
			"bits_per_component": bpc_value,
			"colorspace": colorspace_token,
			"components": components,
			"image_mask": bool(image_mask),
			"smask": smask,
			"explicit_mask": explicit_mask,
			"primary": False,
			"content_sha256": None,
			"decoded_bytes": 0,
			"smask_sha256": None,
		}

	def analyze(self):
		pages = self.page_list()
		if not pages:
			raise PdfStructureError("document has no pages")
		images = self.image_objects()
		page_results = []
		total_placements = 0
		total_mask_draws = 0
		all_placement_objects = set()
		for index, page in enumerate(pages):
			media_box = page["media_box"]
			if not isinstance(media_box, list) or len(media_box) != 4:
				raise PdfStructureError(f"page {index} has an invalid /MediaBox")
			media = [float(self.resolve(item)) for item in media_box]
			if media[0] != 0.0 or media[1] != 0.0:
				raise PdfStructureError(f"page {index} has a MediaBox with a non-zero origin")
			width, height = media[2], media[3]
			if width <= 0.0 or height <= 0.0:
				raise PdfStructureError(f"page {index} has invalid MediaBox dimensions")
			if page["rotate"]:
				raise PdfStructureError(f"page {index} rotation is unsupported")
			resources = page["resources"]
			if not isinstance(resources, dict):
				raise PdfStructureError(f"page {index} has no /Resources dictionary")
			contents = page["dictionary"].get("/Contents")
			if contents is None:
				raise PdfStructureError(f"page {index} has no /Contents")
			if isinstance(contents, list):
				content_streams = contents
			else:
				content_streams = [contents]
			content = bytearray()
			for item in content_streams:
				stream = self.resolve(item)
				decoded = self.decode_stream(stream)
				content += decoded
				content += b"\n"
			placements = []
			mask_draws = 0
			interpreter = _ContentInterpreter(self, images, width, height, index, placements)
			interpreter.run(bytes(content), resources, [], [1.0, 0.0, 0.0, 1.0, 0.0, 0.0])
			mask_draws += interpreter.mask_draws
			for placement in placements:
				all_placement_objects.add(placement["image_object"])
			total_placements += len(placements)
			total_mask_draws += mask_draws
			page_results.append({
				"index": index,
				"width": width,
				"height": height,
				"placements": placements,
				"mask_draws": mask_draws,
				"placement_count": len(placements),
			})
		primary_objects = [info for info in images.values() if info["primary"]]
		mask_objects = [info for info in images.values() if not info["primary"]]
		unique_content = sorted({info["content_sha256"] for info in primary_objects if info["content_sha256"]})
		primary_drawn = sorted({info["object"] for info in primary_objects if info["object"] in all_placement_objects})
		return {
			"pages": page_results,
			"page_count": len(pages),
			"total_placements": total_placements,
			"total_mask_draws": total_mask_draws,
			"embedded_image_objects_total": len(images),
			"embedded_primary_image_objects": len(primary_objects),
			"embedded_mask_image_objects": len(mask_objects),
			"drawn_primary_image_objects": len(primary_drawn),
			"unique_decoded_images": len(unique_content),
			"unique_decoded_image_sha256": unique_content,
			"image_objects": {
				str(number): {
					"primary": info["primary"],
					"width": info["width"],
					"height": info["height"],
					"colorspace": info["colorspace"],
					"bits_per_component": info["bits_per_component"],
					"image_mask": info["image_mask"],
					"smask": info["smask"],
					"content_sha256": info["content_sha256"],
					"smask_sha256": info["smask_sha256"],
				}
				for number, info in sorted(images.items())
			},
		}

	def first_image_object_to_png(self, number):
		raise PdfStructureError("image extraction to PNG is not supported by this limited inspector")


class _ContentInterpreter:
	def __init__(self, document, images, page_width, page_height, page_index, placements):
		self.document = document
		self.images = images
		self.page_width = page_width
		self.page_height = page_height
		self.page_index = page_index
		self.placements = placements
		self.mask_draws = 0

	def run(self, content, resources, form_chain, initial_ctm):
		lexer = _ObjectParser(content, 0)
		ctm = list(initial_ctm)
		stack = []
		operands = []
		while True:
			lexer.skip_space()
			if lexer.position >= len(content):
				break
			byte = content[lexer.position]
			if byte in b"()<>[]{}/%":
				try:
					operands.append(lexer.parse_value(allow_ref=False))
				except PdfStructureError as error:
					raise PdfStructureError(f"page {self.page_index}: {error}") from error
				continue
			if byte in b"+-.0123456789":
				operands.append(lexer.parse_number_bytes())
				continue
			operator = lexer.read_regular()
			if not operator:
				raise PdfStructureError(f"page {self.page_index}: unexpected content byte {byte}")
			if operator in (b"BI", b"ID", b"EI"):
				raise PdfStructureError(f"page {self.page_index}: inline images are unsupported")
			if operator == b"q":
				stack.append(list(ctm))
			elif operator == b"Q":
				if not stack:
					raise PdfStructureError(f"page {self.page_index}: unbalanced Q operator")
				ctm = stack.pop()
			elif operator == b"cm":
				if len(operands) != 6 or not all(isinstance(item, (int, float)) for item in operands):
					raise PdfStructureError(f"page {self.page_index}: malformed cm operands")
				matrix = [float(item) for item in operands]
				ctm = _matrix_multiply(matrix, ctm)
			elif operator == b"Do":
				if len(operands) != 1 or not isinstance(operands[-1], str) or not operands[-1].startswith("/"):
					raise PdfStructureError(f"page {self.page_index}: malformed Do operands")
				self._do(operands[-1], resources, form_chain, ctm)
			elif operator in (b"sh",):
				raise PdfStructureError(f"page {self.page_index}: shading paint is unsupported")
			elif operator in (b"scn", b"SCN") and operands and isinstance(operands[-1], str):
				raise PdfStructureError(f"page {self.page_index}: pattern paint is unsupported")
			elif operator == b"Tj":
				# text operands are already skipped; nothing to account for images
				pass
			# Other operators (path construction/paint, text placement/state, colour,
			# line style, marked content) do not draw images in this fixture.
			operands = []

	def _do(self, name, resources, form_chain, ctm):
		xobjects = self.document.resolve(resources.get("/XObject"))
		if not isinstance(xobjects, dict):
			raise PdfStructureError(f"page {self.page_index}: resources have no /XObject dictionary")
		reference = xobjects.get(name)
		if reference is None:
			raise PdfStructureError(f"page {self.page_index}: XObject {name} is not in page resources")
		stream = self.document.resolve(reference)
		if not isinstance(stream, PdfStream):
			raise PdfStructureError(f"page {self.page_index}: XObject {name} is not a stream")
		subtype = self.document.resolve(stream.dictionary.get("/Subtype"))
		object_number = reference.number if isinstance(reference, PdfRef) else stream.object_number
		if subtype == "/Form":
			if object_number in form_chain:
				raise PdfStructureError(f"page {self.page_index}: recursive Form XObject {object_number}")
			if len(form_chain) >= 16:
				raise PdfStructureError(f"page {self.page_index}: Form XObject nesting is too deep")
			form_resources = stream.dictionary.get("/Resources")
			if form_resources is None:
				form_resources = resources
			else:
				form_resources = self.document.resolve(form_resources)
			if not isinstance(form_resources, dict):
				raise PdfStructureError(f"page {self.page_index}: Form XObject {object_number} has invalid resources")
			matrix_value = self.document.resolve(stream.dictionary.get("/Matrix"))
			form_ctm = list(ctm)
			if matrix_value is not None:
				if not isinstance(matrix_value, list) or len(matrix_value) != 6:
					raise PdfStructureError(f"page {self.page_index}: Form XObject {object_number} has a malformed /Matrix")
				matrix = [float(self.document.resolve(item)) for item in matrix_value]
				form_ctm = _matrix_multiply(matrix, ctm)
			content = self.document.decode_stream(stream)
			self.run(content, form_resources, form_chain + [object_number], form_ctm)
			return
		if subtype == "/Image":
			info = self.images.get(object_number)
			if info is None:
				# An image stream not discovered in the document scan means the
				# object table and resources disagree.
				raise PdfStructureError(f"page {self.page_index}: image XObject {object_number} was not found in the document")
			if info["image_mask"]:
				self.mask_draws += 1
				return
			corners = [
				_transform_point(ctm, 0.0, 0.0),
				_transform_point(ctm, 1.0, 0.0),
				_transform_point(ctm, 0.0, 1.0),
				_transform_point(ctm, 1.0, 1.0),
			]
			xs = [point[0] for point in corners]
			ys = [point[1] for point in corners]
			x0, x1 = min(xs), max(xs)
			y0, y1 = min(ys), max(ys)
			# Convert the PDF default (bottom-left) page box to the top-left
			# y-down space the layout frames and json-report use.
			top = self.page_height - y1
			left = x0
			placement = {
				"image_object": object_number,
				"resource_name": name,
				"via_form": bool(form_chain),
				"form_chain": list(form_chain),
				"bbox": [round(left, 4), round(top, 4), round(x1 - x0, 4), round(y1 - y0, 4)],
				"content_sha256": info["content_sha256"],
				"pixel_width": info["width"],
				"pixel_height": info["height"],
				"smask": info["smask"],
			}
			self.placements.append(placement)
			return
		raise PdfStructureError(f"page {self.page_index}: unsupported XObject subtype {subtype!r}")


def analyze_pdf_bytes(data):
	document = PdfDocument(data)
	return document.analyze()


def analyze_pdf_file(path):
	with open(path, "rb") as handle:
		return analyze_pdf_bytes(handle.read())


if __name__ == "__main__":
	import json
	import sys
	if len(sys.argv) != 2:
		raise SystemExit("usage: pdf_structure.py FILE.pdf")
	try:
		result = analyze_pdf_file(sys.argv[1])
	except PdfStructureError as error:
		raise SystemExit(f"pdf_structure: {error}")
	print(json.dumps(result, indent=2, sort_keys=True))
