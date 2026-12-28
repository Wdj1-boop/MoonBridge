///| Binary report formats implemented without external runtime dependencies.

///|
fn report_zip_crc32(data : Bytes) -> UInt {
  let mut crc = 0xffffffffU
  for byte in data {
    crc = crc ^ byte.to_int().reinterpret_as_uint()
    for _ in 0..<8 {
      crc = if (crc & 1U) == 1U { (crc >> 1) ^ 0xedb88320U } else { crc >> 1 }
    }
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
fn report_zip(entries : Array[(String, Bytes)]) -> Bytes {
  let localHeaders : Array[Bytes] = []
  let centrals : Array[Bytes] = []
  let offsets : Array[Int] = []
  let body = @buffer.Buffer()
  for entry in entries {
    let (name, data) = entry
    let nameBytes = @utf8.encode(name)
    let crc = report_zip_crc32(data)
    offsets.push(body.length())
    let localHeader = @buffer.Buffer()
    report_zip_le32(localHeader, 0x04034b50U)
    report_zip_le16(localHeader, 20)
    report_zip_le16(localHeader, 0)
    report_zip_le16(localHeader, 0)
    report_zip_le16(localHeader, 0)
    report_zip_le16(localHeader, 0)
    report_zip_le32(localHeader, crc)
    report_zip_le32(localHeader, data.length().reinterpret_as_uint())
    report_zip_le32(localHeader, data.length().reinterpret_as_uint())
    report_zip_le16(localHeader, nameBytes.length())
    report_zip_le16(localHeader, 0)
    localHeader.write_bytesview(nameBytes)
    localHeader.write_bytesview(data)
    let localBytes = localHeader.to_bytes()
    localHeaders.push(localBytes)
    body.write_bytesview(localBytes)
    let central = @buffer.Buffer()
    report_zip_le32(central, 0x02014b50U)
    report_zip_le16(central, 20)
    report_zip_le16(central, 20)
    report_zip_le16(central, 0)
    report_zip_le16(central, 0)
    report_zip_le16(central, 0)
    report_zip_le16(central, 0)
    report_zip_le32(central, crc)
    report_zip_le32(central, data.length().reinterpret_as_uint())
    report_zip_le32(central, data.length().reinterpret_as_uint())
    report_zip_le16(central, nameBytes.length())
    report_zip_le16(central, 0)
    report_zip_le16(central, 0)
    report_zip_le16(central, 0)
    report_zip_le16(central, 0)
    report_zip_le32(central, 0U)
    report_zip_le32(central, offsets[offsets.length() - 1].reinterpret_as_uint())
    central.write_bytesview(nameBytes)
    centrals.push(central.to_bytes())
  }
  let centralOffset = body.length()
  for item in centrals { body.write_bytesview(item) }
  let centralSize = body.length() - centralOffset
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
fn report_xml_text(value : String) -> String {
  value.replace(old="&", new="&amp;").replace(old="<", new="&lt;").replace(old=">", new="&gt;").replace(old="\"", new="&quot;").replace(old="'", new="&apos;")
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
fn report_xlsx_row(rowIndex : Int, cells : Array[Json]) -> String {
  let parts = StringBuilder()
  parts.write_string("<row r=\"" + rowIndex.to_string() + "\">")
  for i in 0..<cells.length() {
    let cell = cells[i]
    let reference = report_xlsx_column(i) + rowIndex.to_string()
    if cell is Number(_) {
      parts.write_string("<c r=\"" + reference + "\"><v>" + report_value_text(cell) + "</v></c>")
    } else {
      let text = if cell == @json.null { "" } else if cell is String(_) { str(cell) } else { cell.stringify() }
      parts.write_string("<c r=\"" + reference + "\" t=\"inlineStr\"><is><t>" + report_xml_text(text) + "</t></is></c>")
    }
  }
  parts.write_string("</row>")
  parts.to_string()
}

///|
fn report_xlsx(rows : Array[Array[Json]]) -> Bytes {
  let sheetRows : Array[String] = []
  for i in 0..<rows.length() { sheetRows.push(report_xlsx_row(i + 1, rows[i])) }
  let sheet = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>" + sheetRows.join("") + "</sheetData></worksheet>"
  let workbook = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets><sheet name=\"报表\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"
  let types = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/></Types>"
  let packageRels = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"
  let workbookRels = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>"
  report_zip([
    ("[Content_Types].xml", @utf8.encode(types)),
    ("_rels/.rels", @utf8.encode(packageRels)),
    ("xl/workbook.xml", @utf8.encode(workbook)),
    ("xl/_rels/workbook.xml.rels", @utf8.encode(workbookRels)),
    ("xl/worksheets/sheet1.xml", @utf8.encode(sheet)),
  ])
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
fn report_pdf(rows : Array[Array[Json]], title : String) -> Bytes {
  let content = StringBuilder()
  content.write_string(report_pdf_text_line(title, 45, 800, 14))
  let mut y = 770
  let maxRows = if rows.length() > 42 { 42 } else { rows.length() }
  for i in 0..<maxRows {
    let cells = rows[i]
    let text = cells.map(cell => if cell == @json.null { "" } else if cell is String(_) { str(cell) } else { cell.stringify() }).join("  |  ")
    content.write_string(report_pdf_text_line(if text.length() > 160 { text[:160].to_owned() } else { text }, 45, y, 8))
    y -= 17
  }
  if rows.length() > maxRows {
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
