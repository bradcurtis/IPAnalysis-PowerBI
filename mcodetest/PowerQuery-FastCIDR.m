// =============================================
// File: PowerQuery-FastCIDR.m
// Purpose: Fast CIDR parsing using a lookup table for block sizes, for local file testing in Power BI.
// Date: 2026-01-09
// Description:
//   - Uses pre-calculated block sizes for all CIDR prefixes found in data
//   - Parses and normalizes IP expressions
//   - Optimized for performance
// =============================================

// FAST CIDR PARSING WITH LOOKUP TABLE
// Uses pre-calculated block sizes for all CIDR prefixes found in data

let
  // CIDR Lookup Table - All prefix lengths found in fdswv30900 2025-12-17
  CIDRLookup = #table(
    {"PrefixLength", "BlockSize"},
    {
      {18, 16384},
      {19, 8192},
      {20, 4096},
      {22, 1024},
      {23, 512},
      {24, 256},
      {25, 128},
      {26, 64},
      {27, 32},
      {28, 16},
      {29, 8},
      {30, 4},
      {31, 2},
      {32, 1},
      {8, 16777216},
      {16, 65536}
    }
  ),

  // StripQuotes: Removes surrounding quotes from text
  // Handles both single and double quotes
  StripQuotes = (t as nullable text) as nullable text =>
    let
      s = if t = null then null else Text.Trim(t),
      u = if s = null then null else if (Text.Length(s) >= 2 and Text.At(s, 0) = """" and Text.At(s, Text.Length(s)-1) = """" ) then Text.Range(s, 1, Text.Length(s)-2) else s,
      v = if u = null then null else if (Text.Length(u) >= 2 and Text.At(u, 0) = "'" and Text.At(u, Text.Length(u)-1) = "'") then Text.Range(u, 1, Text.Length(u)-2) else u
    in
      v,

  // IPv4ToInt: Converts an IPv4 address from text to a 32-bit integer
  IPv4ToInt = (ip as text) as number =>
    let
      parts = Text.Split(ip, "."),
      nums  = List.Transform(parts, each Number.FromText(_)),
      value = (((nums{0} * 256 + nums{1}) * 256 + nums{2}) * 256 + nums{3})
    in
      value,

  // ParseExpression: Parses CIDR or IP range expressions and returns record with StartInt and EndInt
  // Supports CIDR notation, hyphenated ranges, and single IPs
  ParseExpression = (expr as nullable text) as nullable record =>
    let
      cleaned = StripQuotes(expr),
      result = if cleaned = null or cleaned = "" then null
        else if Text.Contains(cleaned, "/") then
          let
            parts = Text.Split(cleaned, "/"),
            baseIP = parts{0},
            prefixLen = Number.FromText(parts{1}),
            baseInt = IPv4ToInt(baseIP),
            // Fast lookup instead of calculation
            lookupRow = Table.SelectRows(CIDRLookup, each [PrefixLength] = prefixLen),
            blockSize = if Table.RowCount(lookupRow) > 0 then lookupRow{0}[BlockSize] else null,
            networkInt = if blockSize <> null then Number.IntegerDivide(baseInt, blockSize) * blockSize else null,
            broadcastInt = if blockSize <> null then networkInt + blockSize - 1 else null,
            rec = [StartInt = networkInt, EndInt = broadcastInt]
          in
            rec
        else if Text.Contains(cleaned, "-") then
          let
            parts = Text.Split(cleaned, "-"),
            startIP = Text.Trim(parts{0}),
            endIP = Text.Trim(parts{1}),
            rec = [StartInt = IPv4ToInt(startIP), EndInt = IPv4ToInt(endIP)]
          in
            rec
        else
          let
            ipInt = IPv4ToInt(cleaned),
            rec = [StartInt = ipInt, EndInt = ipInt]
          in
            rec
    in
      result,

  // Test cases
  TestData = #table(
    {"CIDR"},
    {
      {"10.217.225.128/26"},
      {"10.217.64.160/27"},
      {"172.16.0.0/20"},
      {"192.168.1.0/24"},
      {"10.0.0.0/22"}
    }
  ),

  WithParsed = Table.AddColumn(TestData, "Parsed", each ParseExpression([CIDR])),
  Expanded = Table.ExpandRecordColumn(WithParsed, "Parsed", {"StartInt", "EndInt"}),
  Typed = Table.TransformColumnTypes(Expanded, {
    {"StartInt", Int64.Type},
    {"EndInt", Int64.Type}
  }),
  
  // Add display columns
  WithCalcs = Table.AddColumn(
    Table.AddColumn(
      Typed,
      "IPCount", each [EndInt] - [StartInt] + 1, Int64.Type
    ),
    "Status", each if [StartInt] <> null and [EndInt] <> null then "✓ Success" else "✗ Failed", type text
  )

in
  WithCalcs
