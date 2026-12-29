///|
fn report_test_u32(data : Bytes, offset : Int) -> UInt {
  (data[offset].to_int().reinterpret_as_uint() & 0xffU) +
  (data[offset + 1].to_int().reinterpret_as_uint() & 0xffU) * 256U +
  (data[offset + 2].to_int().reinterpret_as_uint() & 0xffU) * 65536U +
  (data[offset + 3].to_int().reinterpret_as_uint() & 0xffU) * 16777216U
}

///|
fn report_test_u16(data : Bytes, offset : Int) -> Int {
  (data[offset].to_int() & 0xff) + (data[offset + 1].to_int() & 0xff) * 256
}

///|
test "report zip CRC table vectors and single-pass archive layout" {
  assert_eq(report_zip_crc32(@utf8.encode("")), 0U)
  assert_eq(report_zip_crc32(@utf8.encode("a")), 0xe8b7be43U)
  assert_eq(report_zip_crc32(@utf8.encode("abc")), 0x352441c2U)
  assert_eq(report_zip_crc32(@utf8.encode("123456789")), 0xcbf43926U)
  assert_eq(
    report_zip_crc32(@utf8.encode("The quick brown fox jumps over the lazy dog")),
    0x414fa339U,
  )
  // Every byte value 0..255 exercises the table lookup for high and low halves.
  let payloadBuf = @buffer.Buffer()
  for i in 0..<512 {
    payloadBuf.write_byte((i % 256).to_int64().to_byte())
  }
  let payload = payloadBuf.to_bytes()
  assert_eq(payload.length(), 512)
  let name1 = "a.bin"
  let name2 = "中文.bin"
  let name2Bytes = @utf8.encode(name2)
  let second = @utf8.encode("second-entry")
  let entries : Array[(String, Bytes)] = [(name1, payload), (name2, second)]
  let archive = report_zip(entries)
  let crc1 = report_zip_crc32(payload)
  let crc2 = report_zip_crc32(second)
  // First local header starts at offset 0 and carries its own CRC and sizes.
  assert_eq(report_test_u32(archive, 0), 0x04034b50U)
  assert_eq(report_test_u32(archive, 14), crc1)
  assert_eq(report_test_u32(archive, 18), payload.length().reinterpret_as_uint())
  assert_eq(report_test_u32(archive, 22), payload.length().reinterpret_as_uint())
  assert_eq(report_test_u16(archive, 26), name1.length())
  assert_eq(report_test_u16(archive, 28), 0)
  // Second local header follows the first payload immediately.
  let secondLocal = 30 + name1.length() + payload.length()
  assert_eq(report_test_u32(archive, secondLocal), 0x04034b50U)
  assert_eq(report_test_u32(archive, secondLocal + 14), crc2)
  assert_eq(report_test_u32(archive, secondLocal + 18), second.length().reinterpret_as_uint())
  assert_eq(report_test_u16(archive, secondLocal + 26), name2Bytes.length())
  // Central directory records point at their own local headers.
  let centralOffset = secondLocal + 30 + name2Bytes.length() + second.length()
  assert_eq(report_test_u32(archive, centralOffset), 0x02014b50U)
  assert_eq(report_test_u32(archive, centralOffset + 16), crc1)
  assert_eq(report_test_u32(archive, centralOffset + 42), 0U)
  let secondCentral = centralOffset + 46 + name1.length()
  assert_eq(report_test_u32(archive, secondCentral), 0x02014b50U)
  assert_eq(report_test_u32(archive, secondCentral + 16), crc2)
  assert_eq(report_test_u32(archive, secondCentral + 42), secondLocal.reinterpret_as_uint())
  let eocd = archive.length() - 22
  assert_eq(report_test_u32(archive, eocd), 0x06054b50U)
  assert_eq(report_test_u16(archive, eocd + 8), 2)
  assert_eq(report_test_u16(archive, eocd + 10), 2)
  assert_eq(report_test_u32(archive, eocd + 12), (eocd - centralOffset).reinterpret_as_uint())
  assert_eq(report_test_u32(archive, eocd + 16), centralOffset.reinterpret_as_uint())
  assert_eq(eocd, secondCentral + 46 + name2Bytes.length())
}

///|
fn report_test_xml_text_legacy(out : @buffer.Buffer, value : String) -> Unit {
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
      '&' => out.write_string_utf8("&amp;")
      '<' => out.write_string_utf8("&lt;")
      '>' => out.write_string_utf8("&gt;")
      '"' => out.write_string_utf8("&quot;")
      '\'' => out.write_string_utf8("&apos;")
      _ => out.write_char_utf8(c)
    }
  }
}

///|
fn report_test_xlsx_row_legacy(
  parts : @buffer.Buffer,
  rowIndex : Int,
  cells : Array[Json],
  columnNames : Array[String],
) -> Unit {
  let rowText = rowIndex.to_string()
  parts.write_string_utf8("<row r=\"")
  parts.write_string_utf8(rowText)
  parts.write_string_utf8("\">")
  for i in 0..<cells.length() {
    let cell = cells[i]
    let column = if i < columnNames.length() { columnNames[i] } else { report_xlsx_column(i) }
    parts.write_string_utf8("<c r=\"")
    parts.write_string_utf8(column)
    parts.write_string_utf8(rowText)
    if cell is Number(_) {
      parts.write_string_utf8("\"><v>")
      parts.write_string_utf8(report_value_text(cell))
      parts.write_string_utf8("</v></c>")
    } else {
      let text = if cell == @json.null { "" } else if cell is String(_) { str(cell) } else { cell.stringify() }
      parts.write_string_utf8("\" t=\"inlineStr\"><is><t>")
      report_test_xml_text_legacy(parts, text)
      parts.write_string_utf8("</t></is></c>")
    }
  }
  parts.write_string_utf8("</row>")
}

///|
fn report_test_xlsx_row(
  parts : @buffer.Buffer,
  rowIndex : Int,
  cells : Array[Json],
  columnNames : Array[String],
) -> Unit {
  let prefixes : Array[Bytes] = []
  for column in columnNames {
    prefixes.push(@utf8.encode("<c r=\"" + column))
  }
  report_xlsx_row_into_prepared(
    parts,
    rowIndex,
    cells,
    prefixes,
  )
}

///|
test "report xlsx row writer escapes XML and extends column names" {
  let row = @buffer.Buffer()
  report_test_xlsx_row(
    row,
    7,
    [Json::string("A&B<C>\"D\"'E'"), Json::number(3.5), @json.null, Json::string("x")],
    ["A", "B", "C", "D"],
  )
  assert_eq(
    @utf8.decode_lossy(row.to_bytes()),
    "<row r=\"7\"><c r=\"A7\" t=\"inlineStr\"><is><t>A&amp;B&lt;C&gt;&quot;D&quot;&apos;E&apos;</t></is></c><c r=\"B7\"><v>3.5</v></c><c r=\"C7\" t=\"inlineStr\"><is><t></t></is></c><c r=\"D7\" t=\"inlineStr\"><is><t>x</t></is></c></row>",
  )
  // Columns beyond the supplied names fall back to computed A..Z names.
  let wider = @buffer.Buffer()
  report_test_xlsx_row(wider, 1, [Json::string("a"), Json::string("b"), Json::string("c")], [
    "A",
  ])
  let text = @utf8.decode_lossy(wider.to_bytes())
  assert_true(text.contains("<c r=\"B1\""))
  assert_true(text.contains("<c r=\"C1\""))
}

///|
test "report base64 encoder matches standard output for all byte remainders and sizes" {
  assert_eq(report_base64_encode(b""), "")
  assert_eq(report_base64_encode(b"f"), "Zg==")
  assert_eq(report_base64_encode(b"fo"), "Zm8=")
  assert_eq(report_base64_encode(b"foo"), "Zm9v")
  assert_eq(report_base64_encode(b"foob"), "Zm9vYg==")
  assert_eq(report_base64_encode(b"fooba"), "Zm9vYmE=")
  assert_eq(report_base64_encode(b"foobar"), "Zm9vYmFy")
  let lengths : Array[Int] = []
  for i in 0..<130 { lengths.push(i) }
  for extra in [255, 256, 1025] { lengths.push(extra) }
  for length in lengths {
    let buf = @buffer.Buffer()
    for i in 0..<length {
      buf.write_byte(((i * 37 + 11) % 256).to_int64().to_byte())
    }
    let data = buf.to_bytes()
    assert_eq(report_base64_encode(data), @base64.encode(data))
  }
  let high = Bytes::from_array([b'\xff', b'\x80', b'\x00', b'\xfe'])
  assert_eq(report_base64_encode(high), @base64.encode(high))
}
///|
test "report csv streaming writer matches cell helper for quoting and neutralization" {
  let values = [
    "", "plain", "=1,2", "'x", "a\"b", "a,b", "a\nb", "a\rb", "\tvalue", "-1",
    "+cmd", "@x", "中文,值", "😀\"q", "a\"b,c",
  ]
  for value in values {
    let direct = StringBuilder()
    report_csv_write_cell(direct, value)
    assert_eq(direct.to_string(), report_csv_cell(value))
  }
  let rows : Array[Array[String]] = [
    ["a", "b,c"], [], ["=SUM(A1)", "x\"y", ""], ["普通", "1", "2.5"],
  ]
  let streamed = StringBuilder()
  for row in rows { report_csv_write_row(streamed, row) }
  let expected = rows.map(row => report_csv_line(row)).join("")
  assert_eq(streamed.to_string(), expected)
  // Row-level streaming into a shared buffer matches independent line strings.
  let shared = StringBuilder()
  for value in ["a", "b,c"] {
    if value != "a" { shared.write_char(',') }
    report_csv_write_cell(shared, value)
  }
  shared.write_string("\r\n")
  assert_eq(shared.to_string(), "a,\"b,c\"\r\n")
}

///|
test "report pdf rows prefix matches full table rendering at the page cap" {
  let rows : Array[Array[Json]] = []
  for i in 0..<60 {
    rows.push([
      Json::string("行-\{i}"),
      Json::number(i.to_double()),
      if i % 4 == 0 { @json.null } else { Json::string("值<\{i}>&\"quoted\"") },
    ])
  }
  let title = "我的订单报表"
  let capped = rows[:REPORT_PDF_MAX_ROWS].to_owned()
  let full = report_pdf(rows, title)
  let prefix = report_pdf_rows(capped, rows.length(), title)
  assert_true(full == prefix)
  // Exactly at the cap and below it render without the continuation note.
  let exact = report_pdf(capped, title)
  let exactPrefix = report_pdf_rows(capped, REPORT_PDF_MAX_ROWS, title)
  assert_true(exact == exactPrefix)
  let shortRows = rows[:10].to_owned()
  assert_true(
    report_pdf(shortRows, title) == report_pdf_rows(shortRows, shortRows.length(), title),
  )
  // A table past the cap carries the continuation note; the capped prefix
  // without the true total does not, proving `totalRows` drives the note.
  let cappedWithoutTotal = report_pdf_rows(capped, REPORT_PDF_MAX_ROWS, title)
  assert_true(full.length() > cappedWithoutTotal.length())
  // One row past the cap already emits the note.
  let overCap = report_pdf_row_count_note_check()
  assert_true(overCap)
}

///|
fn report_pdf_row_count_note_check() -> Bool {
  let rows : Array[Array[Json]] = []
  for i in 0..<43 {
    rows.push([Json::string("r\{i}")])
  }
  let capped = rows[:REPORT_PDF_MAX_ROWS].to_owned()
  let full = report_pdf(rows, "上限")
  let prefix = report_pdf_rows(capped, 43, "上限")
  full == prefix &&
  full.length() > report_pdf_rows(capped, REPORT_PDF_MAX_ROWS, "上限").length()
}
///|
test "report xlsx prepared writer matches legacy output for slices, escapes and wide columns" {
  let columnNames : Array[String] = []
  for i in 0..<30 {
    columnNames.push(report_xlsx_column(i))
  }
  let columnPrefixes : Array[Bytes] = []
  for column in columnNames {
    columnPrefixes.push(@utf8.encode("<c r=\"" + column))
  }
  let rows : Array[Array[Json]] = [
    [
      Json::string(""),
      Json::string("plain 文本"),
      Json::string("A&B<C>\"D\"'E'"),
      Json::string("&<>\""),
      Json::string("'&'"),
      Json::string("emoji 😀 & 中文"),
      Json::string("line\tbreak\n"),
      Json::number(0.0),
      Json::number(-12.5),
      Json::number(123456789.25),
      @json.null,
      Json::boolean(true),
      Json::boolean(false),
      Json::object({ "k": Json::string("v&") }),
      Json::array([Json::number(1.0)]),
    ],
    [Json::string("x")],
    [],
  ]
  for rowIndex in [1, 9, 10, 99, 999, 12345, 50000] {
    for cells in rows {
      let legacy = @buffer.Buffer()
      report_test_xlsx_row_legacy(legacy, rowIndex, cells, columnNames)
      let prepared = @buffer.Buffer()
      report_xlsx_row_into_prepared(
        prepared,
        rowIndex,
        cells,
        columnPrefixes,
      )
      assert_true(prepared.to_bytes() == legacy.to_bytes())
      let wrapped = @buffer.Buffer()
      report_test_xlsx_row(wrapped, rowIndex, cells, columnNames)
      assert_true(wrapped.to_bytes() == legacy.to_bytes())
    }
  }
  // When fewer column names are supplied, prepared falls back to computed
  // A..Z/AA.. column names exactly like the legacy writer.
  let narrowColumns = ["A"]
  let narrowPrefixes : Array[Bytes] = [@utf8.encode("<c r=\"A")]
  let narrowRow : Array[Json] = [
    Json::string("first"),
    Json::string("second &"),
    Json::number(3.0),
  ]
  for rowIndex in [1, 27, 100000] {
    let legacy = @buffer.Buffer()
    report_test_xlsx_row_legacy(legacy, rowIndex, narrowRow, narrowColumns)
    let prepared = @buffer.Buffer()
    report_xlsx_row_into_prepared(
      prepared,
      rowIndex,
      narrowRow,
      narrowPrefixes,
    )
    assert_true(prepared.to_bytes() == legacy.to_bytes())
  }
}
///|
test "report xlsx table streams rows byte-identically to materialized rows" {
  let columns : Array[String] = ["orderId", "amount", "note", "missing"]
  let prefixRows : Array[Array[Json]] = [
    [Json::string("报表名称"), Json::string("月度 & <经营>"), Json::string("生成时间"), Json::string("t0"), Json::string("数据截止"), Json::string("t1")],
    [Json::string("完整性"), Json::string("COMPLETE"), Json::string("数据范围"), Json::string("CURRENT_DEPARTMENT"), Json::string("导出时间"), Json::string("t2")],
    [Json::string("统计口径"), Json::string("订单数(ORDER_COUNT COUNT v1)")],
    [Json::string("部分成功说明"), Json::string("无"), Json::string("导出说明"), Json::string("")],
    columns.map(column => Json::string("列-" + column)),
  ]
  let rows : Array[Json] = [
    { "orderId": "O1", "amount": 12.5, "note": "A&B<C>\"D\"'E'", "hidden": "nope" },
    { "orderId": "O2", "amount": -3.0, "note": "emoji 😀 & 中文" },
    { "orderId": "O3", "note": @json.null },
    { "hidden": "only hidden" },
    Json::number(7),
  ]
  let materialized : Array[Array[Json]] = []
  for prefix in prefixRows {
    materialized.push(prefix)
  }
  for row_ in rows {
    let values : Array[Json] = []
    for column in columns {
      values.push(get(row_, column))
    }
    materialized.push(values)
  }
  assert_true(report_xlsx_table(prefixRows, rows, columns) == report_xlsx(materialized))
  assert_true(report_xlsx_table(prefixRows, [], columns) == report_xlsx(prefixRows))
}

///|
test "report export columns filter schema fields and fallback first visible row" {
  let context : Json = {
    "allowedFields": ["orderId", "amount"],
    "metrics": [{ "code": "order_count" }],
    "dimensions": [{ "code": "order_month" }],
  }
  let schema : Json = [
    { "key": "orderId", "label": "订单号" },
    { "key": "removedField", "label": "已撤权" },
    { "key": "amount", "label": "" },
  ]
  let rows : Array[Json] = [
    { "secret": "x", "amount": 2, "orderId": "O1", "ownerId": "u1" },
  ]
  let (columns, header, allowed) = report_export_columns(schema, rows, context)
  assert_eq(columns, ["orderId", "amount"])
  assert_eq(header, ["订单号", "amount"])
  assert_true(allowed.contains("order_count"))
  assert_false(allowed.contains("removedField"))
  let (fallbackColumns, fallbackHeader, _) = report_export_columns(
    @json.null,
    rows,
    context,
  )
  assert_eq(fallbackColumns, ["amount", "orderId"])
  assert_eq(fallbackHeader, ["amount", "orderId"])
  assert_false(fallbackColumns.contains("secret"))
  assert_false(fallbackColumns.contains("ownerId"))
  let (nullColumns, _, _) = report_export_columns(schema, rows, @json.null)
  assert_eq(nullColumns, [])
  let (nullFallback, _, _) = report_export_columns(@json.null, rows, @json.null)
  assert_eq(nullFallback, [])
}
///|
/// Independent byte-at-a-time CRC-32 reference used to verify the slicing-by-8
/// implementation across every block/tail boundary size.
fn report_test_crc32_bitwise(data : Bytes) -> UInt {
  let mut crc = 0xffffffffU
  for byte in data {
    crc = crc ^ (byte.to_int().reinterpret_as_uint() & 0xffU)
    for _ in 0..<8 {
      crc = if (crc & 1U) == 1U { (crc >> 1) ^ 0xedb88320U } else { crc >> 1 }
    }
  }
  crc ^ 0xffffffffU
}

///|
test "report zip CRC32 slicing matches bitwise reference across lengths" {
  let sizes : Array[Int] = []
  for size in 0..<80 {
    sizes.push(size)
  }
  for size in [255, 256, 257, 1023, 1024, 1025, 4099] {
    sizes.push(size)
  }
  for size in sizes {
    let data = Bytes::makei(size, i => ((i * 37 + (i >> 4) * 11 + size) & 255).to_byte())
    assert_eq(report_zip_crc32(data), report_test_crc32_bitwise(data))
  }
}
