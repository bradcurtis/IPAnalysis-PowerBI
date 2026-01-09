// =============================================
// File: PowerQuery-LocalTest-Minimal-Summary.m
// Purpose: Produces per-connector counts and detects consecutive single-IP sequences (>= 11) for local file testing.
// Date: 2026-01-09
// Description:
//   - Loads local export files
//   - Parses and normalizes IP expressions
//   - Detects consecutive single-IP blocks
//   - Produces summary counts
// =============================================

// POWER BI MINIMAL SUMMARY - LOCAL FILE TEST
// Produces per-connector counts and detects consecutive single-IP sequences (>= 11)

let
  // ========= PARAMETERS =========
  LocalFolderPath = "C:\Development\IPLookup\exports",
  FilterDate = "2025-12-17",              // e.g., 2025-12-17
  FilterServer = "fdswv30900",            // e.g., fdswv30900
  FilterConnector = "",                   // Optional: e.g., "TLS", "Exempt-Unrestricted" (empty = all)

  // ========= HELPERS =========
  StripQuotes = (t as nullable text) as nullable text =>
    let
      s = if t = null then null else Text.Trim(t),
      u = if s = null then null else if (Text.Length(s) >= 2 and Text.At(s, 0) = """" and Text.At(s, Text.Length(s)-1) = """" ) then Text.Range(s, 1, Text.Length(s)-2) else s,
      v = if u = null then null else if (Text.Length(u) >= 2 and Text.At(u, 0) = "'" and Text.At(u, Text.Length(u)-1) = "'") then Text.Range(u, 1, Text.Length(u)-2) else u
    in
      v,

  IPv4ToInt = (ip as text) as number =>
    let
      parts = Text.Split(ip, "."),
      nums  = List.Transform(parts, each Number.FromText(_)),
      value = (((nums{0} * 256 + nums{1}) * 256 + nums{2}) * 256 + nums{3})
    in
      value,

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
            mask = Number.BitwiseShiftLeft(4294967295, 32 - prefixLen),
            networkInt = Number.BitwiseAnd(baseInt, mask),
            broadcastInt = Number.BitwiseOr(networkInt, Number.BitwiseXor(mask, 4294967295)),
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

  ParseFileName = (name as text) as record =>
    let
      datePart       = try Text.BeforeDelimiter(name, "-Relay-") otherwise "",
      afterRelay     = try Text.AfterDelimiter(name, "Relay-") otherwise name,
      beforeSuffix   = try Text.BeforeDelimiter(afterRelay, "-IPRangeExport.csv") otherwise afterRelay,
      server         = try Text.BeforeDelimiter(beforeSuffix, "-") otherwise beforeSuffix,
      connectorPart  = try Text.AfterDelimiter(beforeSuffix, server & "-") otherwise "",
      result         = [ExportDate = datePart, Server = server, Connector = connectorPart]
    in
      result,

  NormalizeCsvTable = (filePath as text, exportDate as text, server as text, connector as text) as table =>
    let
      Csv          = Csv.Document(File.Contents(filePath), [Delimiter=",", Encoding=65001, QuoteStyle=QuoteStyle.Csv]),
      Promoted     = Table.PromoteHeaders(Csv, [PromoteAllScalars=true]),
      Typed        = Table.TransformColumnTypes(Promoted, {{"Expression", type text}}),
      WithLineNum  = Table.AddIndexColumn(Typed, "LineNumber", 2, 1, Int64.Type),
      WithParsed   = Table.AddColumn(WithLineNum, "Parsed", each try ParseExpression([Expression]) otherwise null),
      Filtered     = Table.SelectRows(WithParsed, each [Parsed] <> null),
      Expanded     = Table.ExpandRecordColumn(Filtered, "Parsed", {"StartInt", "EndInt"}, {"StartInt", "EndInt"}),
      WithMeta     = Table.AddColumn(
                      Table.AddColumn(
                        Table.AddColumn(
                          Table.AddColumn(Expanded, "ExportDate", each exportDate, type text),
                          "Server",   each server,   type text
                        ),
                        "Connector", each connector, type text
                      ),
                      "SourceFile", each filePath, type text
                    ),
      Reordered    = Table.SelectColumns(WithMeta, {"Expression","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","LineNumber"})
    in
      Reordered,

  // ========= INGEST FROM LOCAL FOLDER =========
  Source = Folder.Files(LocalFolderPath),
  
  // Filter to IPRangeExport files, exclude Anonymous, AND filter by date+server
  FilteredFiles = Table.SelectRows(
    Source,
    each Text.Contains([Name], "IPRangeExport.csv") and 
         not Text.Contains([Name], "Anonymous") and
         Text.Contains([Name], "-Relay-") and
         Text.Contains([Name], FilterDate) and
         Text.Contains([Name], FilterServer)
  ),

  // Add parsed metadata
  WithParsedMeta = Table.AddColumn(
    Table.AddColumn(
      Table.AddColumn(
        FilteredFiles,
        "ParsedDate",   each ParseFileName([Name])[ExportDate],   type text
      ),
      "ParsedServer",   each ParseFileName([Name])[Server],   type text
    ),
    "ParsedConnector", each ParseFileName([Name])[Connector], type text
  ),

  // Optional: filter by a specific connector to reduce data volume
  FilteredMeta = if FilterConnector <> "" then Table.SelectRows(WithParsedMeta, each [ParsedConnector] = FilterConnector) else WithParsedMeta,

  // Normalize each CSV
  Normalized = Table.AddColumn(
    FilteredMeta,
    "NormalizedRows",
    each try NormalizeCsvTable([Folder Path] & [Name], [ParsedDate], [ParsedServer], [ParsedConnector]) otherwise Table.FromRecords({})
  ),

  // Combine all rows
  Combined = Table.ExpandTableColumn(
    Table.SelectColumns(Normalized, {"NormalizedRows"}),
    "NormalizedRows",
    {"Expression","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","LineNumber"}
  ),

  // ========= DERIVED METRICS =========
  WithLen = Table.AddColumn(Combined, "RangeLen", each [EndInt] - [StartInt] + 1, Int64.Type),

  // Singles only (deduped to avoid duplicate IPs affecting sequences)
  Singles = Table.SelectRows(WithLen, each [RangeLen] = 1),
  SinglesDedup = Table.Distinct(Singles, {"ExportDate","Server","Connector","StartInt"}),

  // Group singles by date/server/connector and compute consecutive sequences (>= 11)
  SinglesGrouped = Table.Group(SinglesDedup, {"ExportDate","Server","Connector"}, {{"Rows", each _, type table}}),
  WithSeqStats = Table.AddColumn(SinglesGrouped, "SeqStats", each 
      let
        rows = [Rows],
        Sorted = Table.Sort(rows, {{"StartInt", Order.Ascending}}),
        Indexed = Table.AddIndexColumn(Sorted, "Idx", 0, 1, Int64.Type),
        WithKey = Table.AddColumn(Indexed, "Key", each Number.From([StartInt]) - Number.From([Idx]), Int64.Type),
        Grouped = Table.Group(WithKey, {"Key"}, {{"Count", each Table.RowCount(_), Int64.Type}, {"MinIP", each List.Min([StartInt]), Int64.Type}, {"MaxIP", each List.Max([StartInt]), Int64.Type}}),
        Filtered = Table.SelectRows(Grouped, each [Count] >= 11),
        WithLenSeq = Table.AddColumn(Filtered, "SeqLen", each [MaxIP] - [MinIP] + 1, Int64.Type),
        SeqCount = Table.RowCount(WithLenSeq),
        SeqIPs = if SeqCount = 0 then 0 else List.Sum(WithLenSeq[SeqLen])
      in
        [SeqCount = SeqCount, SeqIPs = SeqIPs]
    ),
  SeqExpanded = Table.ExpandRecordColumn(WithSeqStats, "SeqStats", {"SeqCount","SeqIPs"}, {"ConsecutiveSinglesSequencesCount","ConsecutiveSinglesIPs"}),
  ConsecutiveSinglesSummary = Table.SelectColumns(SeqExpanded, {"ExportDate","Server","Connector","ConsecutiveSinglesSequencesCount","ConsecutiveSinglesIPs"}),

  // Range classification and aggregation
  RangeSummary = Table.Group(WithLen, {"ExportDate","Server","Connector"}, {
      {"TotalRows", each Table.RowCount(_), Int64.Type},
      {"SinglesCount", each Table.RowCount(Table.SelectRows(_, each [RangeLen] = 1)), Int64.Type},
      {"ShortRangeCount", each Table.RowCount(Table.SelectRows(_, each [RangeLen] > 1 and [RangeLen] < 11)), Int64.Type},
      {"ShortRangeIPs", each List.Sum(Table.AddColumn(Table.SelectRows(_, each [RangeLen] > 1 and [RangeLen] < 11), "Len", each [RangeLen], Int64.Type)[Len]), Int64.Type},
      {"LongRangeCount", each Table.RowCount(Table.SelectRows(_, each [RangeLen] >= 11)), Int64.Type},
      {"LongRangeIPs", each List.Sum(Table.AddColumn(Table.SelectRows(_, each [RangeLen] >= 11), "Len", each [RangeLen], Int64.Type)[Len]), Int64.Type}
    }),

  // Join consecutive singles stats into range summary
  SummaryJoined = Table.NestedJoin(RangeSummary, {"ExportDate","Server","Connector"}, ConsecutiveSinglesSummary, {"ExportDate","Server","Connector"}, "Seq", JoinKind.LeftOuter),
  SummaryFinal = Table.ExpandTableColumn(SummaryJoined, "Seq", {"ConsecutiveSinglesSequencesCount","ConsecutiveSinglesIPs"}, {"ConsecutiveSinglesSequencesCount","ConsecutiveSinglesIPs"})

in
  SummaryFinal