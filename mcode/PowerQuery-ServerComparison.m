// =============================================
// File: PowerQuery-ServerComparison.m
// Purpose: Compares IP ranges between two servers on a given date, optimized for Power BI.
// Date: 2026-01-09
// Description:
//   - Loads files from local folder or SharePoint
//   - Parses and normalizes IP expressions
//   - Compares ranges between two servers
//   - Optimized for performance and reporting
// =============================================

// POWER BI SERVER COMPARISON - OPTIMIZED VERSION
// Compares IP ranges between two servers on a given date

let
  // ========= PARAMETERS =========
  LocalFolderPath = "C:\Development\IPLookup\exports",
  ComparisonDate = "2025-12-17",           // e.g., 2025-12-17
  ServerA = "fdswv30900",                  // First server to compare
  ServerB = "fdswv09480",                  // Second server to compare
  UseSharePointSource = false,              // Toggle pulling from SharePoint instead of local folder
  SharePointSiteUrl = "https://fda.sharepoint.com/sites/ODT-EaaS-Team",
  SharePointFolderFilter = "Shared Documents/Files Exported/Connector Export",
  IPColumnName = "Expression",             // CSV column name containing IP addresses/CIDR blocks
  MaxComparisonRows = 5000,                // Limit comparison results to avoid slowdowns

  // ========= HELPERS (reused from main script) =========
  BlockSizeLookup = [
    #"8" = 16777216,
    #"16" = 65536,
    #"18" = 16384,
    #"19" = 8192,
    #"20" = 4096,
    #"22" = 1024,
    #"23" = 512,
    #"24" = 256,
    #"25" = 128,
    #"26" = 64,
    #"27" = 32,
    #"28" = 16,
    #"29" = 8,
    #"30" = 4,
    #"31" = 2,
    #"32" = 1
  ],

  StripQuotes = (t as nullable text) as nullable text =>
    let
      s = if t = null then null else Text.Trim(t),
      u = if s = null then null else if (Text.Length(s) >= 2 and Text.At(s, 0) = """" and Text.At(s, Text.Length(s)-1) = """") then Text.Range(s, 1, Text.Length(s)-2) else s,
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

  IntToIPv4 = (int as number) as text =>
    let
      octet1 = Number.IntegerDivide(int, 16777216),
      rem1 = Number.Mod(int, 16777216),
      octet2 = Number.IntegerDivide(rem1, 65536),
      rem2 = Number.Mod(rem1, 65536),
      octet3 = Number.IntegerDivide(rem2, 256),
      octet4 = Number.Mod(rem2, 256),
      result = Text.Combine({Text.From(octet1), Text.From(octet2), Text.From(octet3), Text.From(octet4)}, ".")
    in
      result,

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
            blockSize = Record.FieldOrDefault(BlockSizeLookup, Text.From(prefixLen), null),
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

  ParseFileName = (name as any) as record =>
    let
      nText          = try Text.From(name) otherwise "",
      datePart       = try Text.BeforeDelimiter(nText, "-Relay-") otherwise "",
      afterRelay     = try Text.AfterDelimiter(nText, "Relay-") otherwise nText,
      beforeSuffix   = try Text.BeforeDelimiter(afterRelay, "-IPRangeExport.csv") otherwise afterRelay,
      server         = try Text.BeforeDelimiter(beforeSuffix, "-") otherwise beforeSuffix,
      connectorPart  = try Text.AfterDelimiter(beforeSuffix, server & "-") otherwise "",
      result         = [ExportDate = datePart, Server = server, Connector = connectorPart]
    in
      result,

  // Normalizes a CSV once per file
  NormalizeCsvTable = (filePath as text, exportDate as text, server as text, connector as text) as table =>
    let
      Csv          = Csv.Document(File.Contents(filePath), [Delimiter=",", Encoding=65001, QuoteStyle=QuoteStyle.Csv]),
      Promoted     = Table.PromoteHeaders(Csv, [PromoteAllScalars=true]),
      Typed        = Table.TransformColumnTypes(Promoted, {{IPColumnName, type text}}),
      WithLineNum  = Table.AddIndexColumn(Typed, "LineNumber", 2, 1, Int64.Type),
      WithParsed   = Table.AddColumn(WithLineNum, "Parsed", each try ParseExpression(Record.Field(_, IPColumnName)) otherwise null),
      Filtered     = Table.SelectRows(WithParsed, each if [Parsed] = null then false else true),
      Expanded     = Table.ExpandRecordColumn(Filtered, "Parsed", {"StartInt", "EndInt"}, {"StartInt", "EndInt"}),
      TypedInts    = Table.TransformColumnTypes(Expanded, {{"StartInt", Int64.Type}, {"EndInt", Int64.Type}}),
      ValidInts    = Table.SelectRows(TypedInts, each [StartInt] <> null and [EndInt] <> null),
      Renamed      = Table.RenameColumns(ValidInts, {{IPColumnName, "IP"}}),
      WithMeta     = Table.AddColumn(
                      Table.AddColumn(
                        Table.AddColumn(
                          Table.AddColumn(Renamed, "ExportDate", each exportDate, type text),
                          "Server",   each server,   type text
                        ),
                        "Connector", each connector, type text
                      ),
                      "SourceFile", each filePath, type text
                    ),
      Reordered    = Table.SelectColumns(WithMeta, {"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","LineNumber"})
    in
      Reordered,

  NormalizeCsvTableBinary = (content as binary, sourceFile as text, exportDate as text, server as text, connector as text) as table =>
    let
      Csv          = Csv.Document(content, [Delimiter=",", Encoding=65001, QuoteStyle=QuoteStyle.Csv]),
      Promoted     = Table.PromoteHeaders(Csv, [PromoteAllScalars=true]),
      Typed        = Table.TransformColumnTypes(Promoted, {{IPColumnName, type text}}),
      WithLineNum  = Table.AddIndexColumn(Typed, "LineNumber", 2, 1, Int64.Type),
      WithParsed   = Table.AddColumn(WithLineNum, "Parsed", each try ParseExpression(Record.Field(_, IPColumnName)) otherwise null),
      Filtered     = Table.SelectRows(WithParsed, each if [Parsed] = null then false else true),
      Expanded     = Table.ExpandRecordColumn(Filtered, "Parsed", {"StartInt", "EndInt"}, {"StartInt", "EndInt"}),
      TypedInts    = Table.TransformColumnTypes(Expanded, {{"StartInt", Int64.Type}, {"EndInt", Int64.Type}}),
      ValidInts    = Table.SelectRows(TypedInts, each [StartInt] <> null and [EndInt] <> null),
      Renamed      = Table.RenameColumns(ValidInts, {{IPColumnName, "IP"}}),
      WithMeta     = Table.AddColumn(
                      Table.AddColumn(
                        Table.AddColumn(
                          Table.AddColumn(Renamed, "ExportDate", each exportDate, type text),
                          "Server",   each server,   type text
                        ),
                        "Connector", each connector, type text
                      ),
                      "SourceFile", each sourceFile, type text
                    ),
      Reordered    = Table.SelectColumns(WithMeta, {"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","LineNumber"})
    in
      Reordered,

  // ========= DATA INGESTION =========
  SourceRaw = if UseSharePointSource
              then SharePoint.Files(SharePointSiteUrl, [ApiVersion=15])
              else Folder.Files(LocalFolderPath),

  Source = if UseSharePointSource
           then Table.SelectRows(SourceRaw, each Text.Contains([Folder Path], SharePointFolderFilter))
           else SourceRaw,

  // Filter for BOTH servers on the comparison date (no server filtering yet)
  FilteredFiles = 
    let
      Base = Table.SelectRows(
        Source,
        each Text.Contains([Name], "IPRangeExport.csv") and 
             not Text.Contains([Name], "Anonymous") and
             Text.Contains([Name], "-Relay-") and
             Text.Contains([Name], ComparisonDate) and
             (Text.Contains([Name], ServerA) or Text.Contains([Name], ServerB))
      )
    in
      Base,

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

  Normalized = Table.AddColumn(
    WithParsedMeta,
    "NormalizedRows",
    each 
      if UseSharePointSource 
      then (try NormalizeCsvTableBinary([Content], [Folder Path] & [Name], [ParsedDate], [ParsedServer], [ParsedConnector]) otherwise Table.FromRecords({}))
      else (try NormalizeCsvTable([Folder Path] & [Name], [ParsedDate], [ParsedServer], [ParsedConnector]) otherwise Table.FromRecords({}))
  ),

  Combined = Table.ExpandTableColumn(
    Table.SelectColumns(Normalized, {"NormalizedRows"}),
    "NormalizedRows",
    {"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","LineNumber"}
  ),

  CombinedTyped = Table.TransformColumnTypes(Combined, {
    {"StartInt", Int64.Type},
    {"EndInt", Int64.Type},
    {"LineNumber", Int64.Type}
  }),

  // Split by server
  DataServerA = Table.SelectRows(CombinedTyped, each [Server] = ServerA),
  DataServerB = Table.SelectRows(CombinedTyped, each [Server] = ServerB),

  // Buffer for reuse
  DataServerABuffered = Table.Buffer(DataServerA),
  DataServerBBuffered = Table.Buffer(DataServerB),

  // ========= COMPARISON LOGIC =========
  // Helper: Check if range A overlaps with any range in B (exact or partial)
  HasOverlap = (aStart as number, aEnd as number, rangesB as list) as logical =>
    List.AnyTrue(
      List.Transform(rangesB, each aEnd >= _[StartInt] and aStart <= _[EndInt]),
      true
    ),

  // Helper: Find partial overlaps for a given A range against B ranges
  FindPartialOverlaps = (aStart as number, aEnd as number, rangesB as list) as list =>
    List.Select(rangesB, each _[EndInt] >= aStart and _[StartInt] <= aEnd and not (_[StartInt] = aStart and _[EndInt] = aEnd)),

  // Group each server's data by connector for comparison
  GroupedA = Table.Group(DataServerABuffered, {"Connector"}, {{"Rows", each _, type table}}),
  GroupedB = Table.Group(DataServerBBuffered, {"Connector"}, {{"Rows", each _, type table}}),

  // For each connector, find: exact matches, exact misses, and partial overlaps
  
  ComparisonByConnector = List.Transform(
    Table.ToRecords(GroupedA),
    (connectorA) =>
      let
        connectorName = connectorA[Connector],
        rowsA = connectorA[Rows],
        rowsARecords = Table.ToRecords(rowsA),
        
        // Find matching connector in B, or use empty table
        matchB = Table.SelectRows(GroupedB, each [Connector] = connectorName),
        rowsB = if Table.RowCount(matchB) > 0 then matchB{0}[Rows] else #table({"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","LineNumber"}, {}),
        rowsBRecords = Table.ToRecords(rowsB),
        
        // For each range in A, determine its relationship to B
        WithBComparison = List.Transform(
          rowsARecords,
          (recA) =>
            let
              aStart = recA[StartInt],
              aEnd = recA[EndInt],
              // Find exact match
              exactMatchB = List.Select(rowsBRecords, each [StartInt] = aStart and [EndInt] = aEnd),
              // Find partial overlaps
              partialB = FindPartialOverlaps(aStart, aEnd, rowsBRecords),
              // Determine relationship
              relationship = if List.Count(exactMatchB) > 0 then "ExactMatch"
                            else if List.Count(partialB) > 0 then "PartialOverlap"
                            else "OnlyIn" & ServerA
            in
              recA & [Relationship = relationship, PartialOverlaps = partialB]
        ),

        // For each range in B, check if it's in A
        WithAComparison = List.Transform(
          rowsBRecords,
          (recB) =>
            let
              bStart = recB[StartInt],
              bEnd = recB[EndInt],
              exactMatchA = List.Select(rowsARecords, each [StartInt] = bStart and [EndInt] = bEnd),
              partialA = FindPartialOverlaps(bStart, bEnd, rowsARecords),
              relationship = if List.Count(exactMatchA) > 0 then "ExactMatch"
                            else if List.Count(partialA) > 0 then "PartialOverlap"
                            else "OnlyIn" & ServerB
            in
              recB & [Relationship = relationship, PartialOverlaps = partialA]
        ),

        // Filter A results to only show non-exact matches
        AExactMatches = List.Select(WithBComparison, each [Relationship] = "ExactMatch"),
        ADifferences = List.Select(WithBComparison, each [Relationship] <> "ExactMatch"),

        // Filter B results to only show differences not already in A
        BDifferences = List.Select(WithAComparison, each [Relationship] <> "ExactMatch"),

        // Convert A differences to table with standardized columns
        ADiffTable = Table.FromRecords(
          List.Transform(
            ADifferences,
            (rec) =>
              [
                IP = rec[IP],
                StartInt = rec[StartInt],
                EndInt = rec[EndInt],
                ExportDate = rec[ExportDate],
                Server = rec[Server],
                Connector = rec[Connector],
                SourceFile = rec[SourceFile],
                LineNumber = rec[LineNumber],
                DifferenceType = rec[Relationship],
                OverlapCount = List.Count(rec[PartialOverlaps]),
                PartialOverlapIPs = if rec[Relationship] = "PartialOverlap" 
                                    then Text.Combine(List.Transform(rec[PartialOverlaps], each [IP]), "; ")
                                    else null
              ]
          )
        ),

        // Convert B differences to table
        BDiffTable = Table.FromRecords(
          List.Transform(
            BDifferences,
            (rec) =>
              [
                IP = rec[IP],
                StartInt = rec[StartInt],
                EndInt = rec[EndInt],
                ExportDate = rec[ExportDate],
                Server = rec[Server],
                Connector = rec[Connector],
                SourceFile = rec[SourceFile],
                LineNumber = rec[LineNumber],
                DifferenceType = rec[Relationship],
                OverlapCount = List.Count(rec[PartialOverlaps]),
                PartialOverlapIPs = if rec[Relationship] = "PartialOverlap" 
                                    then Text.Combine(List.Transform(rec[PartialOverlaps], each [IP]), "; ")
                                    else null
              ]
          )
        ),

        // Combine both sets of differences
        AllDiffs = Table.Combine({ADiffTable, BDiffTable})
      in
        AllDiffs
  ),

  // Flatten results from all connectors
  AllDifferences = Table.Combine(ComparisonByConnector),

  // Add range length for context
  WithRangeLen = Table.AddColumn(
    AllDifferences,
    "RangeLength",
    each [EndInt] - [StartInt] + 1,
    Int64.Type
  ),

  // Type conversions
  WithTypes = Table.TransformColumnTypes(WithRangeLen, {
    {"StartInt", Int64.Type},
    {"EndInt", Int64.Type},
    {"LineNumber", Int64.Type},
    {"OverlapCount", Int64.Type}
  }),

  // Limit and sort
  Limited = Table.FirstN(WithTypes, MaxComparisonRows),
  Sorted = Table.Sort(Limited, {
    {"DifferenceType", Order.Ascending},
    {"Connector", Order.Ascending},
    {"StartInt", Order.Ascending}
  })

in
  Sorted
