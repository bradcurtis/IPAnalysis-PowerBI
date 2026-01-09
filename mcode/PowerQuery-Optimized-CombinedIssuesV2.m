// =============================================
// File: PowerQuery-Optimized-CombinedIssuesV2.m
// Purpose: Combined overlap and identical detection, compatible with Power BI Service refresh.
// Date: 2026-01-09
// Description:
//   - Loads files from SharePoint
//   - Parses and normalizes IP expressions
//   - Detects overlaps and identicals across connectors
//   - Compatible with Power BI Service refresh
// =============================================

// POWER QUERY M: Combined Overlap & Identical Detection (Power BI Service Compatible)
// This version is compatible with Power BI Service refresh (no dynamic data sources)
let
  // --- CONFIGURATION PARAMETERS ---
  // Use a static SharePoint source for Power BI Service compatibility
  Files = SharePoint.Files("https://fda.sharepoint.com/sites/ODT-EaaS-Team"),
  FolderPathParam = "Shared Documents/Files Exported/Connector Export", // SharePoint folder path
  ExportDateParam = null, // Set to a date string (e.g. "2025-12-17") to filter, or null for all dates
  IPColumnName = "Expression", // Name of the column containing IP expressions in the CSV files

  // --- HELPER FUNCTIONS ---
  IPv4ToInt = (ip as text) as number =>
    let parts = Text.Split(ip, "."), nums = List.Transform(parts, each Number.FromText(_)),
        value = (((nums{0} * 256 + nums{1}) * 256 + nums{2}) * 256 + nums{3})
    in value,
  IntToIPv4 = (int as number) as text =>
    let o1 = Number.IntegerDivide(int, 16777216), r1 = Number.Mod(int, 16777216),
        o2 = Number.IntegerDivide(r1, 65536), r2 = Number.Mod(r1, 65536),
        o3 = Number.IntegerDivide(r2, 256), o4 = Number.Mod(r2, 256)
    in Text.Combine({Text.From(o1), Text.From(o2), Text.From(o3), Text.From(o4)}, "."),
  ParseExpression = (expr as text) as record =>
    if Text.Contains(expr, "/") then
      let parts = Text.Split(expr, "/"), baseIP = parts{0}, prefix = Number.FromText(parts{1}),
          baseInt = IPv4ToInt(baseIP), blockSize = Number.Power(2, 32 - prefix),
          networkInt = Number.IntegerDivide(baseInt, blockSize) * blockSize,
          broadcastInt = networkInt + blockSize - 1
      in [StartInt = networkInt, EndInt = broadcastInt]
    else if Text.Contains(expr, "-") then
      let parts = Text.Split(expr, "-"), s = Text.Trim(parts{0}), e = Text.Trim(parts{1})
      in [StartInt = IPv4ToInt(s), EndInt = IPv4ToInt(e)]
    else [StartInt = IPv4ToInt(expr), EndInt = IPv4ToInt(expr)],
  ParseFileName = (name as text) as record =>
    let
      d = Text.BeforeDelimiter(name, "-Relay-"),
      afterRelay = Text.AfterDelimiter(name, "-Relay-"),
      server = if Text.Contains(afterRelay, "-") then Text.BeforeDelimiter(afterRelay, "-") else afterRelay,
      afterServer = if Text.Contains(afterRelay, "-") then Text.AfterDelimiter(afterRelay, server & "-") else "",
      connector = if Text.Contains(afterServer, "-IPRangeExport.csv") then Text.BeforeDelimiter(afterServer, "-IPRangeExport.csv") else "",
      result = [ExportDate = d, Server = server, Connector = connector]
    in
      if Record.HasFields(result, "ExportDate") and result[ExportDate] <> null and result[ExportDate] <> "" then result else error "ExportDate not found in filename: " & name,

  // --- READ & NORMALIZE ---
  FilesFiltered = Table.SelectRows(Files, each Text.Contains([Folder Path], FolderPathParam)),
  Filtered = if ExportDateParam <> null
    then Table.SelectRows(FilesFiltered, each Text.StartsWith([Name], ExportDateParam) and Text.Contains([Name], "IPRangeExport.csv") and not Text.Contains(Text.Lower([Name]), "anonymous") and Text.Contains([Name], "-Relay-"))
    else Table.SelectRows(FilesFiltered, each Text.Contains([Name], "IPRangeExport.csv") and not Text.Contains(Text.Lower([Name]), "anonymous") and Text.Contains([Name], "-Relay-")),
  WithMeta = Table.AddColumn(Filtered, "Meta", each try ParseFileName([Name]) otherwise null),
  WithValidMeta = Table.SelectRows(WithMeta, each [Meta] <> null and Record.HasFields([Meta], "ExportDate") and [Meta][ExportDate] <> null and [Meta][ExportDate] <> ""),
  ExpandedMeta = Table.ExpandRecordColumn(WithValidMeta, "Meta", {"ExportDate", "Server", "Connector"}),
  ExpandedMetaFiltered = Table.SelectRows(ExpandedMeta, each Record.FieldNames(_) <> null and List.Count(Record.FieldNames(_)) > 0),
  CsvRows = Table.AddColumn(ExpandedMetaFiltered, "Rows", (parent) => let
      csv = Csv.Document(parent[Content], [Delimiter=",", Encoding=65001, QuoteStyle=QuoteStyle.Csv]),
      promoted = Table.PromoteHeaders(csv, [PromoteAllScalars=true]),
      typed = Table.TransformColumnTypes(promoted, {{IPColumnName, type text}}),
      withLine = Table.AddIndexColumn(typed, "LineNumber", 2, 1, Int64.Type),
      parsed = Table.AddColumn(withLine, "Parsed", each try ParseExpression(Record.Field(_, IPColumnName)) otherwise null),
      filtered = Table.SelectRows(parsed, each [Parsed] <> null),
      expanded = Table.ExpandRecordColumn(filtered, "Parsed", {"StartInt", "EndInt"}),
      withMeta = Table.AddColumn(expanded, "ExportDate", (row) => parent[ExportDate]),
      withMeta2 = Table.AddColumn(withMeta, "Server", (row) => parent[Server]),
      withMeta3 = Table.AddColumn(withMeta2, "Connector", (row) => parent[Connector]),
      withPath = Table.AddColumn(withMeta3, "SourceFile", (row) => parent[Folder Path]),
      withName = Table.AddColumn(withPath, "SourceFileName", (row) => parent[Name])
    in withName),
  AllRows = Table.Combine(CsvRows[Rows]),
  Normalized = Table.SelectColumns(AllRows, {IPColumnName, "StartInt", "EndInt", "ExportDate", "Server", "Connector", "SourceFile", "SourceFileName", "LineNumber"}),
  Renamed = Table.RenameColumns(Normalized, {{IPColumnName, "IP"}}),

  // --- 11-Consecutive Single IP Block Detection (merged from SingleIPsIn11ConsecutiveBlock.m) ---
  OnlySingles = Table.SelectRows(Renamed, each [StartInt] = [EndInt] and not Text.Contains([IP], "-") and not Text.Contains([IP], "/")),
  GroupedSingles = Table.Group(OnlySingles, {"ExportDate", "Server", "Connector"}, {"Rows", each _, type table}),
  MarkedGroupsSingles = Table.TransformColumns(
    GroupedSingles,
    {"Rows", (tbl) =>
      let
        ints = tbl[StartInt],
        intSet = List.Transform(ints, each _),
        intSetTable = Table.FromList(intSet, Splitter.SplitByNothing(), {"Int"}),
        intSetList = intSetTable[Int],
        intSetHash = List.Buffer(intSetList),
        FindSequences = List.Generate(
          ()=> [i=0, seq=null],
          each [i] < List.Count(intSetHash),
          each [i=[i]+1, seq=null],
          each
            let n = intSetHash{[i]},
              isStart = not List.Contains(intSetHash, n-1)
            in if isStart then n else null
        ),
        SequenceStarts = List.RemoveNulls(FindSequences),
        SequenceBlocks = List.Transform(SequenceStarts, (start) =>
          let
            len = List.Count(List.Generate(()=>start, (x)=>List.Contains(intSetHash, x), (x)=>x+1)),
            block = List.Generate(()=>start, (x)=>List.Contains(intSetHash, x), (x)=>x+1)
          in [Start=start, Length=len, Block=block]
        ),
        LongBlocks = List.Select(SequenceBlocks, each _[Length] >= 11),
        AllBlockInts = List.Combine(List.Transform(LongBlocks, each _[Block])),
        AddBlockFlag = Table.AddColumn(tbl, "IsIn11ConsecutiveBlock", each List.Contains(AllBlockInts, [StartInt]), type logical)
      in AddBlockFlag
    }
  ),
  MarkedSingles = Table.Combine(MarkedGroupsSingles[Rows]),
  SinglesIn11ConsecutiveBlock = Table.SelectRows(MarkedSingles, each [IsIn11ConsecutiveBlock] = true),

  // --- OVERLAP DETECTION (SWEEP LINE) ---
  Grouped = Table.Group(Renamed, {"ExportDate", "Server"}, {{"Rows", each _, type table}}),
  WithOverlaps = Table.AddColumn(Grouped, "Overlaps", each let
      tbl = [Rows],
      sorted = Table.Sort(tbl, {{"StartInt", Order.Ascending}, {"EndInt", Order.Ascending}}),
      rows = Table.ToRecords(sorted),
      seed = [Active = {}, Pairs = {}],
      folded = List.Accumulate(rows, seed, (state, current) =>
        let active = List.Select(state[Active], each _[EndInt] >= current[StartInt]),
            newPairs = List.Transform(active, (a) => [Primary = a, Secondary = current]),
            newActive = List.Combine({active, {current}}),
            newPairsList = List.Combine({state[Pairs], newPairs})
        in [Active = newActive, Pairs = newPairsList]),
      pairs = folded[Pairs]
    in pairs),

  // --- IDENTICALS ACROSS CONNECTORS ---
  IdenticalGroups = Table.Group(Renamed, {"ExportDate", "Server", "StartInt", "EndInt"}, {{"Rows", each _, type table}}),
  IdenticalPairs = List.Combine(
    List.Transform(IdenticalGroups[Rows], (tbl) =>
      let recs = Table.ToRecords(tbl) in
        if List.Count(recs) > 1 then
          let
            pairs = List.Transform(recs, (r1) => List.Transform(recs, (r2) => if r1[Connector] <> r2[Connector] then [Primary = r1, Secondary = r2] else null)),
            flatPairs = List.RemoveNulls(List.Combine(pairs)),
            deduped = List.Select(flatPairs, (p) => p[Primary][Connector] < p[Secondary][Connector])
          in deduped
        else {}
    )
  ),

  // --- COMBINE RESULTS ---
  OverlapPairs = List.Combine(WithOverlaps[Overlaps]),
  AllPairs = List.Combine({OverlapPairs, IdenticalPairs}),
  CleanPairs = List.Select(AllPairs, each _ <> null and Value.Is(_, type record)),
  TablePairs = Table.FromRecords(CleanPairs),
  FilteredPairs = Table.SelectRows(TablePairs, each [Primary] <> null and [Secondary] <> null),
  ExpandPrimary = Table.ExpandRecordColumn(FilteredPairs, "Primary", {"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","SourceFileName","LineNumber"}, {"PrimaryIP","Primary_StartInt","Primary_EndInt","Primary_ExportDate","Primary_Server","Primary_Connector","Primary_SourceFile","Primary_SourceFileName","Primary_LineNumber"}),
  ExpandSecondary = Table.ExpandRecordColumn(ExpandPrimary, "Secondary", {"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","SourceFileName","LineNumber"}, {"SecondaryIP","Secondary_StartInt","Secondary_EndInt","Secondary_ExportDate","Secondary_Server","Secondary_Connector","Secondary_SourceFile","Secondary_SourceFileName","Secondary_LineNumber"}),

AddPrimaryRangeSize = Table.AddColumn(ExpandSecondary, "Primary_RangeSize", each if Text.Contains([PrimaryIP], "-") then [Primary_EndInt] - [Primary_StartInt] + 1 else null, Int64.Type),
AddPrimaryIsSmall = Table.AddColumn(AddPrimaryRangeSize, "Primary_IsSmallRange", each if [Primary_RangeSize] <> null and [Primary_RangeSize] < 11 then true else false, type logical),
AddSecondaryRangeSize = Table.AddColumn(AddPrimaryIsSmall, "Secondary_RangeSize", each if Text.Contains([SecondaryIP], "-") then [Secondary_EndInt] - [Secondary_StartInt] + 1 else null, Int64.Type),
AddSecondaryIsSmall = Table.AddColumn(AddSecondaryRangeSize, "Secondary_IsSmallRange", each if [Secondary_RangeSize] <> null and [Secondary_RangeSize] < 11 then true else false, type logical),
WithRelation = Table.AddColumn(AddSecondaryIsSmall, "Relation", each if [Primary_IsSmallRange] = true then "SmallRange" else if [Primary_StartInt] = [Secondary_StartInt] and [Primary_EndInt] = [Secondary_EndInt] and [Primary_Connector] <> [Secondary_Connector] then "Identical" else "Overlap"),
AddSorted = Table.AddColumn(
    WithRelation,
    "SortedFields",
    each [
        SortedIP = List.Sort({[PrimaryIP], [SecondaryIP]}),
        SortedConnector = List.Sort({[Primary_Connector], [Secondary_Connector]}),
        SortedServer = List.Sort({[Primary_Server], [Secondary_Server]}),
        ExportDate = [Primary_ExportDate]
    ]
),
ExpandSorted = Table.ExpandRecordColumn(AddSorted, "SortedFields", {"SortedIP", "SortedConnector", "SortedServer", "ExportDate"}, {"SortedIP", "SortedConnector", "SortedServer", "SortedExportDate"}),
DedupedPairs = Table.Group(
    ExpandSorted,
    {"SortedIP", "SortedConnector", "SortedServer", "SortedExportDate"},
    {{"Row", each Table.FirstN(_,1){0}, type record}}
),
DedupedPairsExpanded = Table.ExpandRecordColumn(DedupedPairs, "Row", Table.ColumnNames(WithRelation)),
AddLinks = Table.AddColumn(
    DedupedPairsExpanded,
    "PrimaryIP_Link",
    each
        let
          fileUrl = Text.Replace([Primary_SourceFile] & [Primary_SourceFileName], " ", "%20"),
          fileUrlEscaped = Text.Replace(fileUrl, "\\", "\\\\")
        in
      fileUrlEscaped
),
AddLinks2 = Table.AddColumn(
    AddLinks,
    "SecondaryIP_Link",
    each
        let
          fileUrl = Text.Replace([Secondary_SourceFile] & [Secondary_SourceFileName], " ", "%20"),
          fileUrlEscaped = Text.Replace(fileUrl, "\\", "\\\\")
        in
          fileUrlEscaped
)

// --- USER INPUT TABLE (for dynamic overlap detection) ---
// (Commented out for Power BI Service compatibility)
// InputIPTable1_WithParsed = Table.AddColumn(InputIPTable1, "Parsed", each try ParseExpression([InputIP]) otherwise [StartInt = null, EndInt = null]),
// InputIPTable1_WithStart = Table.AddColumn(InputIPTable1_WithParsed, "StartInt", each [Parsed][StartInt]),
// InputIPTable1_WithEnd = Table.AddColumn(InputIPTable1_WithStart, "EndInt", each [Parsed][EndInt]),
// InputIPTable1_Final = Table.RemoveColumns(InputIPTable1_WithEnd, {"Parsed"}),
// UserOverlapResults = Table.SelectRows(
//   Renamed,
//   (row) =>
//     List.AnyTrue(
//       List.Transform(
//         InputIPTable1_Final,
//         (input) =>
//           input[StartInt] <> null and input[EndInt] <> null and row[StartInt] <= input[EndInt] and row[EndInt] >= input[StartInt]
//       )
//     )
// )

// Final output: return two separate tables for performance and clarity
in
[
  OverlapAndIdenticalPairs = AddLinks2,
  SinglesIn11ConsecutiveBlock = SinglesIn11ConsecutiveBlock,
  AllNormalizedIPs = Renamed
]
