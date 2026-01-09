// =============================================
// File: PowerQuery-LocalTest-BucketedJoin.m
// Purpose: Uses bucketed self-join via Table.NestedJoin to reduce pairwise scans for overlaps, for local file testing.
// Date: 2026-01-09
// Description:
//   - Loads local export files
//   - Parses and normalizes IP expressions
//   - Uses bucketed join for performance
//   - Reduces pairwise scans for overlap detection
// =============================================

// POWER BI OPTIMIZED VERSION - LOCAL FILE TEST - BUCKETED JOIN
// Uses bucketed self-join via Table.NestedJoin to reduce pairwise scans

let
  // ========= PARAMETERS =========
  LocalFolderPath = "C:\Development\IPLookup\exports",
  FilterDate = "2025-12-17",              // Change to test different dates
  FilterServer = "fdswv30900",            // Change to: fdswv30900, fdswv30901, fdswv09480, fdswv09481
  FilterConnector = "",                    // Optional: set to a connector name to limit (e.g., "TLS" or "Exempt-Unrestricted")
  BucketSize = 8192,                        // Smaller buckets -> fewer candidates; tune: 4096, 8192, 16384, 65536

  // ========= HELPERS =========
  StripQuotes = (t as nullable text) as nullable text =>
    let
      s = if t = null then null else Text.Trim(t),
      u = if s = null then null else if (Text.Length(s) >= 2 and Text.At(s, 0) = """" and Text.At(s, Text.Length(s)-1) = """) then Text.Range(s, 1, Text.Length(s)-2) else s,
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
  JoinLeft = Table.SelectColumns(BucketedRows, {"ExportDate","Server","BucketId","Connector","Expression","LineNumber","SourceFile","StartInt","EndInt"}),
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

  ExpandedCandidates = Table.ExpandTableColumn(
    CandidatesJoin,
    "Candidates",
    {"Connector","Expression","LineNumber","SourceFile","StartInt","EndInt"},
    {"RightConnector","RightExpression","RightLineNumber","RightSourceFile","RightStartInt","RightEndInt"}
  ),

  // ========= FILTER TRUE OVERLAPS AND EXCLUDE SELF =========
  FilteredPairs = Table.SelectRows(
    ExpandedCandidates,
    each [RightStartInt] <= [EndInt] and [RightEndInt] >= [StartInt] and not ([RightSourceFile] = [SourceFile] and [RightLineNumber] = [LineNumber])
  ),

  // ========= CALCULATE DETAILS =========
  WithDetails = Table.AddColumn(
    FilteredPairs,
    "Details",
    each let
      OverlapStart = List.Max({[StartInt], [RightStartInt]}),
      OverlapEnd = List.Min({[EndInt], [RightEndInt]}),
      IsExact = [StartInt] = [RightStartInt] and [EndInt] = [RightEndInt],
      SameConnector = [Connector] = [RightConnector],
      IssueType = if IsExact and SameConnector then "ExactDuplicate-SameConnector"
                  else if IsExact then "ExactDuplicate-AcrossConnectors"
                  else if SameConnector then "PartialOverlap-SameConnector"
                  else "PartialOverlap-AcrossConnectors",
      OverlapDetail = if IsExact then "ExactMatch"
                      else if [StartInt] = [RightStartInt] and [EndInt] > [RightEndInt] then "SecondaryContainedInPrimary"
                      else if [StartInt] = [RightStartInt] and [EndInt] < [RightEndInt] then "PrimaryContainedInSecondary"
                      else if [StartInt] < [RightStartInt] and [EndInt] = [RightEndInt] then "SecondaryContainedInPrimary"
                      else if [StartInt] > [RightStartInt] and [EndInt] = [RightEndInt] then "PrimaryContainedInSecondary"
                      else if [StartInt] <= [RightStartInt] and [EndInt] >= [RightEndInt] then "SecondaryContainedInPrimary"
                      else if [RightStartInt] <= [StartInt] and [RightEndInt] >= [EndInt] then "PrimaryContainedInSecondary"
                      else "PartialOverlap",
      Result = [OverlapStartInt = OverlapStart, OverlapEndInt = OverlapEnd, IssueType = IssueType, OverlapDetail = OverlapDetail]
    in Result
  ),

  ExpandedDetails = Table.ExpandRecordColumn(
    WithDetails,
    "Details",
    {"OverlapStartInt","OverlapEndInt","IssueType","OverlapDetail"},
    {"OverlapStartInt","OverlapEndInt","IssueType","OverlapDetail"}
  ),

  // ========= DEDUPLICATE PAIRS =========
  Deduplicated = Table.Distinct(
    Table.SelectColumns(
      ExpandedDetails,
      {"ExportDate","Server","Connector","Expression","LineNumber","SourceFile","StartInt","EndInt",
       "RightConnector","RightExpression","RightLineNumber","RightSourceFile","RightStartInt","RightEndInt",
       "OverlapStartInt","OverlapEndInt","IssueType","OverlapDetail"}
    )
  ),

  // ========= SUMMARY + SORT =========
  Sorted = Table.Sort(
    Deduplicated,
    {{"ExportDate", Order.Descending},{"Server", Order.Ascending},{"IssueType", Order.Ascending},{"LineNumber", Order.Ascending}}
  )
in
  Sorted
