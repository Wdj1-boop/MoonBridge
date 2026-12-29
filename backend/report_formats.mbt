///| Binary report formats implemented without external runtime dependencies.

///|
/// IEEE 802.3 CRC-32 base table (reflected polynomial 0xedb88320).
fn report_zip_crc32_table() -> FixedArray[UInt] {
  let table : FixedArray[UInt] = FixedArray::make(256, 0U)
  for i in 0..<256 {
    let mut crc = i.reinterpret_as_uint()
    for _ in 0..<8 {
      crc = if (crc & 1U) == 1U { (crc >> 1) ^ 0xedb88320U } else { crc >> 1 }
    }
    table[i] = crc
  }
  table
}

///|
/// Slicing-by-8 CRC-32 tables built once from the base table. Processing eight
/// bytes per iteration with eight lookups cuts loop overhead for large report
/// sheets while producing the exact same reflected CRC-32 value.
let report_zip_crc32_tables : FixedArray[FixedArray[UInt]] = {
  let base = report_zip_crc32_table()
  let tables : FixedArray[FixedArray[UInt]] = FixedArray::make(8, base)
  for k in 1..<8 {
    let prev = tables[k - 1]
    let next : FixedArray[UInt] = FixedArray::make(256, 0U)
    for i in 0..<256 {
      let c = prev[i]
      next[i] = base[(c & 0xffU).reinterpret_as_int()] ^ (c >> 8)
    }
    tables[k] = next
  }
  tables
}

///|
fn report_zip_crc32(data : Bytes) -> UInt {
  let t0 = report_zip_crc32_tables[0]
  let t1 = report_zip_crc32_tables[1]
  let t2 = report_zip_crc32_tables[2]
  let t3 = report_zip_crc32_tables[3]
  let t4 = report_zip_crc32_tables[4]
  let t5 = report_zip_crc32_tables[5]
  let t6 = report_zip_crc32_tables[6]
  let t7 = report_zip_crc32_tables[7]
  let n = data.length()
  let mut crc = 0xffffffffU
  let mut i = 0
  while i + 8 <= n {
    let w0 = data[i].to_int() | (data[i + 1].to_int() << 8) |
      (data[i + 2].to_int() << 16) | (data[i + 3].to_int() << 24)
    let w1 = data[i + 4].to_int() | (data[i + 5].to_int() << 8) |
      (data[i + 6].to_int() << 16) | (data[i + 7].to_int() << 24)
    let one = crc ^ w0.reinterpret_as_uint()
    crc = t7[(one & 0xffU).reinterpret_as_int()] ^
      t6[((one >> 8) & 0xffU).reinterpret_as_int()] ^
      t5[((one >> 16) & 0xffU).reinterpret_as_int()] ^
      t4[((one >> 24) & 0xffU).reinterpret_as_int()] ^
      t3[w1 & 255] ^
      t2[(w1 >> 8) & 255] ^
      t1[(w1 >> 16) & 255] ^
      t0[(w1 >> 24) & 255]
    i += 8
  }
  while i < n {
    let index = ((crc ^ data[i].to_int().reinterpret_as_uint()) & 0xffU).reinterpret_as_int()
    crc = t0[index] ^ (crc >> 8)
    i += 1
  }
  crc ^ 0xffffffffU
}

///|
fn report_zip_le16(buf : @buffer.Buffer, value : Int) -> Unit {
  buf.write_byte((value & 255).to_int64().to_byte())
  buf.write_byte(((value >> 8) & 255).to_int64().to_byte())
}

///|
fn report_zip_le32(buf : @buffer.Buffer, value : UInt) -> Unit {
  buf.write_byte((value & 255U).reinterpret_as_int().to_int64().to_byte())
  buf.write_byte(((value >> 8) & 255U).reinterpret_as_int().to_int64().to_byte())
  buf.write_byte(((value >> 16) & 255U).reinterpret_as_int().to_int64().to_byte())
  buf.write_byte(((value >> 24) & 255U).reinterpret_as_int().to_int64().to_byte())
}

///|
/// Builds a stored (uncompressed) ZIP archive. Local headers, entry payloads and
/// central-directory records are written straight into their final buffers with
/// one pre-sized allocation each, so every entry's payload is copied once instead
/// of passing through per-entry scratch buffers.
fn report_zip(entries : Array[(String, Bytes)]) -> Bytes {
  let names : Array[Bytes] = []
  let mut bodyCapacity = 22
  let mut centralCapacity = 0
  for entry in entries {
    let nameBytes = @utf8.encode(entry.0)
    names.push(nameBytes)
    bodyCapacity += 30 + 2 * nameBytes.length() + entry.1.length()
    centralCapacity += 46 + nameBytes.length()
  }
  let body = @buffer.Buffer(capacity=bodyCapacity)
  let centrals = @buffer.Buffer(capacity=centralCapacity)
  for i in 0..<entries.length() {
    let data = entries[i].1
    let nameBytes = names[i]
    let crc = report_zip_crc32(data)
    let offset = body.length()
    report_zip_le32(body, 0x04034b50U)
    report_zip_le16(body, 20)
    report_zip_le16(body, 0)
    report_zip_le16(body, 0)
    report_zip_le16(body, 0)
    report_zip_le16(body, 0)
    report_zip_le32(body, crc)
    report_zip_le32(body, data.length().reinterpret_as_uint())
    report_zip_le32(body, data.length().reinterpret_as_uint())
    report_zip_le16(body, nameBytes.length())
    report_zip_le16(body, 0)
    body.write_bytesview(nameBytes)
    body.write_bytesview(data)
    report_zip_le32(centrals, 0x02014b50U)
    report_zip_le16(centrals, 20)
    report_zip_le16(centrals, 20)
    report_zip_le16(centrals, 0)
    report_zip_le16(centrals, 0)
    report_zip_le16(centrals, 0)
    report_zip_le16(centrals, 0)
    report_zip_le32(centrals, crc)
    report_zip_le32(centrals, data.length().reinterpret_as_uint())
    report_zip_le32(centrals, data.length().reinterpret_as_uint())
    report_zip_le16(centrals, nameBytes.length())
    report_zip_le16(centrals, 0)
    report_zip_le16(centrals, 0)
    report_zip_le16(centrals, 0)
    report_zip_le16(centrals, 0)
    report_zip_le32(centrals, 0U)
    report_zip_le32(centrals, offset.reinterpret_as_uint())
    centrals.write_bytesview(nameBytes)
  }
  let centralOffset = body.length()
  let centralSize = centrals.length()
  body.write_bytesview(centrals.to_bytes())
  report_zip_le32(body, 0x06054b50U)
  report_zip_le16(body, 0)
  report_zip_le16(body, 0)
  report_zip_le16(body, entries.length())
  report_zip_le16(body, entries.length())
  report_zip_le32(body, centralSize.reinterpret_as_uint())
  report_zip_le32(body, centralOffset.reinterpret_as_uint())
  report_zip_le16(body, 0)
  body.to_bytes()
}

///|
/// Standard (non-URL-safe, padded) Base64 encoder tuned for large report
/// payloads. It uses a 64-character lookup table and three input bytes per
/// four output characters; output matches `@base64.encode` byte for byte.
fn report_base64_encode(data : Bytes) -> String {
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  let table : FixedArray[Char] = FixedArray::make(64, 'A')
  for i in 0..<64 {
    table[i] = alphabet.get_char(i).unwrap_or('A')
  }
  let n = data.length()
  let out = StringBuilder(capacity=((n + 2) / 3) * 4)
  let mut i = 0
  while i + 2 < n {
    let b0 = data[i].to_int() & 255
    let b1 = data[i + 1].to_int() & 255
    let b2 = data[i + 2].to_int() & 255
    let triple = (b0 << 16) | (b1 << 8) | b2
    out.write_char(table[(triple >> 18) & 63])
    out.write_char(table[(triple >> 12) & 63])
    out.write_char(table[(triple >> 6) & 63])
    out.write_char(table[triple & 63])
    i += 3
  }
  let remaining = n - i
  if remaining == 1 {
    let triple = (data[i].to_int() & 255) << 16
    out.write_char(table[(triple >> 18) & 63])
    out.write_char(table[(triple >> 12) & 63])
    out.write_string("==")
  } else if remaining == 2 {
    let triple = ((data[i].to_int() & 255) << 16) |
      ((data[i + 1].to_int() & 255) << 8)
    out.write_char(table[(triple >> 18) & 63])
    out.write_char(table[(triple >> 12) & 63])
    out.write_char(table[(triple >> 6) & 63])
    out.write_char('=')
  }
  out.to_string()
}

///|
priv struct ReportXmlBytes {
  rowOpen : Bytes
  rowTagEnd : Bytes
  numOpen : Bytes
  numClose : Bytes
  strOpen : Bytes
  strClose : Bytes
  rowClose : Bytes
  amp : Bytes
  lt : Bytes
  gt : Bytes
  quot : Bytes
  apos : Bytes
}

///|
let report_xml_bytes : ReportXmlBytes = {
  rowOpen: @utf8.encode("<row r=\""),
  rowTagEnd: @utf8.encode("\">"),
  numOpen: @utf8.encode("\"><v>"),
  numClose: @utf8.encode("</v></c>"),
  strOpen: @utf8.encode("\" t=\"inlineStr\"><is><t>"),
  strClose: @utf8.encode("</t></is></c>"),
  rowClose: @utf8.encode("</row>"),
  amp: @utf8.encode("&amp;"),
  lt: @utf8.encode("&lt;"),
  gt: @utf8.encode("&gt;"),
  quot: @utf8.encode("&quot;"),
  apos: @utf8.encode("&apos;"),
}

///|
fn report_xlsx_column(index : Int) -> String {
  let mut value = index + 1
  let mut output = ""
  while value > 0 {
    let remainder = (value - 1) % 26
    output = String::from_array([('A'.to_int() + remainder).to_char().unwrap_or('A')]) + output
    value = (value - 1) / 26
  }
  output
}

///|
/// Writes XML-escaped text as UTF-8 bytes straight into the destination buffer.
/// Plain text takes the bulk `write_string_utf8` path; only values containing
/// XML metacharacters fall back to the per-character escape loop.
fn report_xml_text_into(out : @buffer.Buffer, value : String) -> Unit {
  let mut needsEscape = false
  for c in value {
    if c == '&' || c == '<' || c == '>' || c == '"' || c == '\'' {
      needsEscape = true
      break
    }
  }
  if !needsEscape {
    out.write_string_utf8(value)
    return
  }
  for c in value {
    match c {
      '&' => out.write_bytesview(report_xml_bytes.amp)
      '<' => out.write_bytesview(report_xml_bytes.lt)
      '>' => out.write_bytesview(report_xml_bytes.gt)
      '"' => out.write_bytesview(report_xml_bytes.quot)
      '\'' => out.write_bytesview(report_xml_bytes.apos)
      _ => out.write_char_utf8(c)
    }
  }
}

///|
fn report_xlsx_column_prefixes(maxColumns : Int) -> Array[Bytes] {
  let prefixes : Array[Bytes] = []
  for i in 0..<maxColumns {
    prefixes.push(@utf8.encode("<c r=\"" + report_xlsx_column(i)))
  }
  prefixes
}

///|
fn report_xlsx_column_prefix(
  index : Int,
  columnPrefixes : Array[Bytes],
) -> Bytes {
  if index < columnPrefixes.length() {
    columnPrefixes[index]
  } else {
    @utf8.encode("<c r=\"" + report_xlsx_column(index))
  }
}

///|
fn report_xlsx_cell_into_prepared(
  parts : @buffer.Buffer,
  prefix : Bytes,
  rowText : String,
  cell : Json,
) -> Unit {
  parts.write_bytesview(prefix)
  parts.write_string_utf8(rowText)
  if cell is Number(_) {
    parts.write_bytesview(report_xml_bytes.numOpen)
    parts.write_string_utf8(report_value_text(cell))
    parts.write_bytesview(report_xml_bytes.numClose)
  } else {
    let text = if cell == @json.null { "" } else if cell is String(_) { str(cell) } else { cell.stringify() }
    parts.write_bytesview(report_xml_bytes.strOpen)
    report_xml_text_into(parts, text)
    parts.write_bytesview(report_xml_bytes.strClose)
  }
}

///|
/// Appends one worksheet row straight into the shared UTF-8 sheet buffer to
/// avoid a per-row intermediate string, a separate String -> Bytes encode pass
/// and repeated per-cell row-number formatting. The row number text is built
/// once per row and reused for the row tag and every cell coordinate.
fn report_xlsx_row_into_prepared(
  parts : @buffer.Buffer,
  rowIndex : Int,
  cells : Array[Json],
  columnPrefixes : Array[Bytes],
) -> Unit {
  let rowText = rowIndex.to_string()
  parts.write_bytesview(report_xml_bytes.rowOpen)
  parts.write_string_utf8(rowText)
  parts.write_bytesview(report_xml_bytes.rowTagEnd)
  for i in 0..<cells.length() {
    report_xlsx_cell_into_prepared(
      parts,
      report_xlsx_column_prefix(i, columnPrefixes),
      rowText,
      cells[i],
    )
  }
  parts.write_bytesview(report_xml_bytes.rowClose)
}

///|
/// Appends one worksheet row read directly from a source object by column key,
/// so export paths stream rows without materializing a per-row values array.
fn report_xlsx_row_from_columns_into_prepared(
  parts : @buffer.Buffer,
  rowIndex : Int,
  row_ : Json,
  columns : Array[String],
  columnPrefixes : Array[Bytes],
) -> Unit {
  let rowText = rowIndex.to_string()
  parts.write_bytesview(report_xml_bytes.rowOpen)
  parts.write_string_utf8(rowText)
  parts.write_bytesview(report_xml_bytes.rowTagEnd)
  for i in 0..<columns.length() {
    report_xlsx_cell_into_prepared(
      parts,
      report_xlsx_column_prefix(i, columnPrefixes),
      rowText,
      get(row_, columns[i]),
    )
  }
  parts.write_bytesview(report_xml_bytes.rowClose)
}

///|
fn report_xlsx_sheet_begin(rowCount : Int, totalCells : Int) -> @buffer.Buffer {
  let sheetBuf = @buffer.Buffer(capacity=1024 + rowCount * 16 + totalCells * 40)
  sheetBuf.write_string_utf8("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>")
  sheetBuf
}

///|
fn report_xlsx_archive(sheet : Bytes) -> Bytes {
  let workbook = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets><sheet name=\"报表\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"
  let types = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/></Types>"
  let packageRels = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"
  let workbookRels = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>"
  report_zip([
    ("[Content_Types].xml", @utf8.encode(types)),
    ("_rels/.rels", @utf8.encode(packageRels)),
    ("xl/workbook.xml", @utf8.encode(workbook)),
    ("xl/_rels/workbook.xml.rels", @utf8.encode(workbookRels)),
    ("xl/worksheets/sheet1.xml", sheet),
  ])
}

///|
/// Reference materialized-row writer. Production XLSX exports stream source
/// rows through `report_xlsx_table`; this wrapper keeps the row-array contract
/// for equivalence tests.
#warnings("-unused_value")
fn report_xlsx(rows : Array[Array[Json]]) -> Bytes {
  let mut maxColumns = 0
  let mut totalCells = 0
  for row in rows {
    totalCells += row.length()
    if row.length() > maxColumns { maxColumns = row.length() }
  }
  let columnPrefixes = report_xlsx_column_prefixes(maxColumns)
  let sheetBuf = report_xlsx_sheet_begin(rows.length(), totalCells)
  for i in 0..<rows.length() {
    report_xlsx_row_into_prepared(sheetBuf, i + 1, rows[i], columnPrefixes)
  }
  sheetBuf.write_string_utf8("</sheetData></worksheet>")
  report_xlsx_archive(sheetBuf.to_bytes())
}

///|
/// Streams a worksheet whose leading rows are prebuilt (metadata and header) and
/// whose data rows come from source objects read by `columns` in order. Output
/// is byte-for-byte identical to materializing each row's values and calling
/// `report_xlsx`, without the per-row arrays or row-number allocations.
fn report_xlsx_table(
  prefixRows : Array[Array[Json]],
  rows : Array[Json],
  columns : Array[String],
) -> Bytes {
  let mut maxColumns = columns.length()
  let mut totalCells = rows.length() * columns.length()
  for row in prefixRows {
    totalCells += row.length()
    if row.length() > maxColumns { maxColumns = row.length() }
  }
  let columnPrefixes = report_xlsx_column_prefixes(maxColumns)
  let sheetBuf = report_xlsx_sheet_begin(prefixRows.length() + rows.length(), totalCells)
  for i in 0..<prefixRows.length() {
    report_xlsx_row_into_prepared(sheetBuf, i + 1, prefixRows[i], columnPrefixes)
  }
  let rowOffset = prefixRows.length()
  for i in 0..<rows.length() {
    report_xlsx_row_from_columns_into_prepared(
      sheetBuf, rowOffset + i + 1, rows[i], columns, columnPrefixes,
    )
  }
  sheetBuf.write_string_utf8("</sheetData></worksheet>")
  report_xlsx_archive(sheetBuf.to_bytes())
}

///|
fn report_hex_upper(data : Bytes) -> String {
  let digits = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C", "D", "E", "F"]
  let out = StringBuilder()
  for byte in data {
    let value = byte.to_int()
    out.write_string(digits[(value >> 4) & 15])
    out.write_string(digits[value & 15])
  }
  out.to_string()
}

///|
fn report_utf16be_hex(text : String) -> String {
  let buf = @buffer.Buffer()
  for c in text.to_array() {
    let code = c.to_int()
    if code <= 0xffff {
      buf.write_byte(((code >> 8) & 255).to_int64().to_byte())
      buf.write_byte((code & 255).to_int64().to_byte())
    } else {
      let value = code - 0x10000
      let high = 0xd800 + (value >> 10)
      let low = 0xdc00 + (value & 1023)
      buf.write_byte(((high >> 8) & 255).to_int64().to_byte())
      buf.write_byte((high & 255).to_int64().to_byte())
      buf.write_byte(((low >> 8) & 255).to_int64().to_byte())
      buf.write_byte((low & 255).to_int64().to_byte())
    }
  }
  report_hex_upper(buf.to_bytes())
}

///|
fn report_pdf_text_line(text : String, x : Int, y : Int, size : Int) -> String {
  "BT /F1 " + size.to_string() + " Tf " + x.to_string() + " " + y.to_string() + " Td <" + report_utf16be_hex(text) + "> Tj ET\n"
}

///|
fn report_pdf_offset_text(value : Int) -> String {
  let text = value.to_string()
  "0000000000"[:10 - text.length()].to_owned() + text + " 00000 n \n"
}

///|
/// The PDF format renders a single fixed page; only the first 42 rows fit.
const REPORT_PDF_MAX_ROWS : Int32 = 42

///|
/// Builds the single-page PDF from the first `REPORT_PDF_MAX_ROWS` rows of a
/// table. `totalRows` is the full table row count, so a truncated `rows`
/// prefix still emits the "use CSV/XLSX" continuation note and the exact
/// same bytes as passing the complete table.
fn report_pdf_rows(
  rows : Array[Array[Json]],
  totalRows : Int32,
  title : String,
) -> Bytes {
  let content = StringBuilder()
  content.write_string(report_pdf_text_line(title, 45, 800, 14))
  let mut y = 770
  let maxRows = if totalRows > REPORT_PDF_MAX_ROWS {
    REPORT_PDF_MAX_ROWS
  } else {
    totalRows
  }
  let available = if rows.length() < maxRows { rows.length() } else { maxRows }
  for i in 0..<available {
    let cells = rows[i]
    let text = cells.map(cell => if cell == @json.null { "" } else if cell is String(_) { str(cell) } else { cell.stringify() }).join("  |  ")
    content.write_string(report_pdf_text_line(if text.length() > 160 { text[:160].to_owned() } else { text }, 45, y, 8))
    y -= 17
  }
  if totalRows > maxRows {
    content.write_string(report_pdf_text_line("其余数据请使用 CSV 或 XLSX 导出。", 45, y, 8))
  }
  let contentText = content.to_string()
  let objects : Array[String] = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
    "<< /Type /Font /Subtype /Type0 /BaseFont /STSong-Light /Encoding /UniGB-UCS2-H /DescendantFonts [6 0 R] >>",
    "<< /Length " + contentText.length().to_string() + " >>\nstream\n" + contentText + "endstream",
    "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /STSong-Light /CIDSystemInfo << /Registry (Adobe) /Ordering (GB1) /Supplement 2 >> /DW 1000 >>",
    "<< /Title <" + report_utf16be_hex(title) + "> /Producer (MoonBridge) >>",
  ]
  let pdf = StringBuilder()
  pdf.write_string("%PDF-1.4\n")
  let offsets : Array[Int] = []
  let mut pdfLength = "%PDF-1.4\n".length()
  for i in 0..<objects.length() {
    offsets.push(pdfLength)
    let chunk = (i + 1).to_string() + " 0 obj\n" + objects[i] + "\nendobj\n"
    pdf.write_string(chunk)
    pdfLength += chunk.length()
  }
  let xref = pdfLength
  pdf.write_string("xref\n0 " + (objects.length() + 1).to_string() + "\n0000000000 65535 f \n")
  for offset in offsets { pdf.write_string(report_pdf_offset_text(offset)) }
  pdf.write_string("trailer\n<< /Size " + (objects.length() + 1).to_string() + " /Root 1 0 R /Info 7 0 R >>\nstartxref\n" + xref.to_string() + "\n%%EOF")
  @utf8.encode(pdf.to_string())
}

///|
#warnings("-unused_value")
fn report_pdf(rows : Array[Array[Json]], title : String) -> Bytes {
  report_pdf_rows(rows, rows.length(), title)
}

///|
fn report_export_mime(fileType : String) -> String {
  match fileType {
    "XLSX" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    "PDF" => "application/pdf"
    _ => "text/csv; charset=utf-8"
  }
}

///|
fn report_export_extension(fileType : String) -> String {
  fileType.to_lower()
}
