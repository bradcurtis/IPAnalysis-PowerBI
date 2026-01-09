// =============================================
// File: PowerQuery-LocalTest-OverlapDetails.m
// Purpose: Separates identical matches from partial overlaps for local file testing in Power BI.
// Date: 2026-01-09
// Description:
//   - Loads local export files
//   - Parses and normalizes IP expressions
//   - Distinguishes identical matches from partial overlaps
//   - Produces detailed overlap report
// =============================================

// POWER BI OVERLAP DETAILS - LOCAL FILE TEST
// Separates identical matches from partial overlaps

let
  // ========= PARAMETERS =========
  LocalFolderPath = "C:\Development\IPLookup\exports",
  FilterDate = "2025-12-17",              // e.g., 2025-12-17
  FilterServer = "fdswv30900",            // e.g., fdswv30900
  FilterConnector = "",                   // Empty = all connectors
  TopN = 2000,                            // Limit preview rows

  // ========= HELPERS =========
  // StripQuotes: Removes surrounding quotes from a string
  StripQuotes = (t as nullable text) as nullable text =>
    let
      s = if t = null then null else Text.Trim(t),
      u = if s = null then null else if (Text.Length(s) >= 2 and Text.At(s, 0) = """" and Text.At(s, Text.Length(s)-1) = """" ) then Text.Range(s, 1, Text.Length(s)-2) else s,
      v = if u = null then null else if (Text.Length(u) >= 2 and Text.At(u, 0) = "'" and Text.At(u, Text.Length(u)-1) = "'") then Text.Range(u, 1, Text.Length(u)-2) else u
    in
      v,

  // IPv4ToInt: Converts an IPv4 address to a 32-bit integer
  IPv4ToInt = (ip as text) as number =>
    let
      parts = Text.Split(ip, "."),
      nums  = List.Transform(parts, each Number.FromText(_)),
      value = (((nums{0} * 256 + nums{1}) * 256 + nums{2}) * 256 + nums{3})
    in
      value,

  // ParseExpression: Parses IP expression and returns network and broadcast addresses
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

  // ParseFileName: Extracts metadata from the export file name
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

  // NormalizeCsvTable: Reads, parses, and normalizes a CSV file containing IP ranges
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

  // ========= FIND OVERLAPS WITH CLASSIFICATION =========
  WithOverlaps = Table.AddColumn(Combined, "Overlaps", each
    let
      current = _,
      candidates = Table.SelectRows(Combined, each
        [ExportDate] = current[ExportDate] and
        [Server] = current[Server] and
        [Connector] = current[Connector] and
        not ([SourceFile] = current[SourceFile] and [LineNumber] = current[LineNumber]) and
        [StartInt] <= current[EndInt] and [EndInt] >= current[StartInt]
      ),
      WithRelation = Table.AddColumn(candidates, "Relation", each
        if [StartInt] = current[StartInt] and [EndInt] = current[EndInt] then "Identical"
        else if [StartInt] >= current[StartInt] and [EndInt] <= current[EndInt] then "SecondaryContainedInPrimary"
        else if current[StartInt] >= [StartInt] and current[EndInt] <= [EndInt] then "PrimaryContainedInSecondary"
        else "PartialOverlap"
      )
    in
      WithRelation
  ),

  // Expand overlaps
  Expanded = Table.ExpandTableColumn(
    WithOverlaps,
    "Overlaps",
    {"Expression","StartInt","EndInt","SourceFile","LineNumber","Relation"},
    {"Secondary_Expression","Secondary_StartInt","Secondary_EndInt","Secondary_SourceFile","Secondary_LineNumber","Relation"}
  ),

  // Remove duplicate pairs (keep only A->B, not B->A)
  UniqueOverlaps = Table.SelectRows(Expanded, each
    [SourceFile] < [Secondary_SourceFile] or
    ([SourceFile] = [Secondary_SourceFile] and [LineNumber] < [Secondary_LineNumber])
  ),

  // Limit preview
  Limited = Table.FirstN(UniqueOverlaps, TopN),

  // Sort by relation (Identical first) then by connector
  Sorted = Table.Sort(Limited, {
    {"Relation", Order.Ascending},
    {"ExportDate", Order.Descending},
    {"Server", Order.Ascending},
    {"Connector", Order.Ascending},
    {"LineNumber", Order.Ascending}
  })

in
  Sorted
