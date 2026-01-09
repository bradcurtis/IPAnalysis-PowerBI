// =============================================
// File: PowerQuery-LocalTest-Summary.m
// Purpose: Optimized summary of overlap pairs via bucketed self-join, for local file testing in Power BI.
// Date: 2026-01-09
// Description:
//   - Loads local export files
//   - Parses and normalizes IP expressions
//   - Uses bucketed join for performance
//   - Produces summary counts without expanding all rows
// =============================================

// POWER BI OPTIMIZED VERSION - LOCAL FILE TEST - SUMMARY ONLY
// Counts overlap pairs via bucketed self-join without expanding rows

let
  // ========= PARAMETERS =========
  LocalFolderPath = "C:\Development\IPLookup\exports",
  FilterDate = "2025-12-17",              // Change to test different dates
  FilterServer = "fdswv30900",            // Change to: fdswv30900, fdswv30901, fdswv09480, fdswv09481
  BucketSize = 8192,                        // Tune for speed: 4096, 8192, 16384, 65536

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

  // Normalize each CSV
  Normalized = Table.AddColumn(
    WithParsedMeta,
    "NormalizedRows",
    each try NormalizeCsvTable([Folder Path] & [Name], [ParsedDate], [ParsedServer], [ParsedConnector]) otherwise Table.FromRecords({})
  ),

  // Combine all rows
  Combined = Table.ExpandTableColumn(
    Table.SelectColumns(Normalized, {"NormalizedRows"}),
    "NormalizedRows",
    {"Expression","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","LineNumber"}
  ),

  // ========= ADD BUCKETS =========
  WithBuckets = Table.AddColumn(
    Table.AddColumn(
      Table.AddColumn(
        Combined,
        "StartBucket", each Number.IntegerDivide([StartInt], BucketSize), Int64.Type
      ),
      "EndBucket", each Number.IntegerDivide([EndInt], BucketSize), Int64.Type
    ),
    "Buckets", each List.Numbers([StartBucket], [EndBucket] - [StartBucket] + 1)
  ),

  ExpandedBuckets = Table.ExpandListColumn(WithBuckets, "Buckets"),
  BucketedRows = Table.RenameColumns(ExpandedBuckets, {{"Buckets", "BucketId"}}),

  // ========= LIGHTEN ROWS FOR JOIN =========
  JoinLeft = Table.SelectColumns(BucketedRows, {"ExportDate","Server","BucketId","SourceFile","LineNumber","StartInt","EndInt"}),
  JoinRight = JoinLeft,

  // ========= BUCKETED SELF-JOIN =========
  CandidatesJoin = Table.NestedJoin(
    JoinLeft,
    {"ExportDate","Server","BucketId"},
    JoinRight,
    {"ExportDate","Server","BucketId"},
    "Candidates",
    JoinKind.Inner
  ),

  // ========= COUNT OVERLAP CANDIDATES PER ROW (NO EXPANSION) =========
  WithCounts = Table.AddColumn(
    CandidatesJoin,
    "OverlapCount",
    each let cand = [Candidates] in Table.RowCount(Table.SelectRows(cand, (r) => r[StartInt] <= [EndInt] and r[EndInt] >= [StartInt] and not (r[SourceFile] = [SourceFile] and r[LineNumber] = [LineNumber])))
  ),

  // ========= GROUP SUMMARY =========
  GroupSummary = Table.Group(
    WithCounts,
    {"ExportDate","Server"},
    {
      {"TotalRows", each Table.RowCount(_), Int64.Type},
      {"TotalOverlapCount", each List.Sum(Table.Column(_, "OverlapCount")), Int64.Type}
    }
  ),

  // Each pair counted twice (left/right), so divide by 2
  Final = Table.AddColumn(GroupSummary, "OverlapPairCount", each Number.IntegerDivide([TotalOverlapCount], 2), Int64.Type),

  Sorted = Table.Sort(Final, {{"ExportDate", Order.Descending},{"Server", Order.Ascending}})
in
  Sorted
