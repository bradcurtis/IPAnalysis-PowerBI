// =============================================
// File: PowerQuery-Optimized-CombinedIssues.m
// Purpose: Combined overlap and identical detection, parameterized for web refresh and flexible source selection.
// Date: 2026-01-09
// Description:
//   - Loads files from SharePoint or local folder
//   - Parses and normalizes IP expressions
//   - Detects overlaps and identicals across connectors
//   - Supports flexible source selection
// =============================================

// POWER QUERY M: Combined Overlap & Identical Detection
// This query loads IP range export files from either a local folder or SharePoint, normalizes them, and detects overlaps and identicals across connectors.
// Configuration is parameterized for web refresh and flexible source selection.
let
  // --- CONFIGURATION PARAMETERS ---
  // Set SourceType to "Local" or "SharePoint" to select data source.
  // For SharePoint, set SharePointSiteUrl to the root site and FolderPathParam to the folder path as shown in SharePoint UI.
  // For Local, set FolderPathParam to the Windows folder path.
  SourceType = "SharePoint", // "Local" or "SharePoint"
  SharePointSiteUrl = "https://fda.sharepoint.com/sites/ODT-EaaS-Team", // SharePoint site root URL
  FolderPathParam = "Shared Documents/Files Exported/Connector Export", // SharePoint folder path or local folder path
  // --Start local config--
  //SourceType = "Local", // "Local" or "SharePoint"
  //FolderPathParam = "C:\Development\IPLookup\exports", // Local folder path
  //SharePointSiteUrl = "https://fda.sharepoint.com/sites/ODT-EaaS-Team", // SharePoint site root URL
  //-- End local config--
  ExportDateParam = null, // Set to a date string (e.g. "2025-12-17") to filter, or null for all dates
  IPColumnName = "Expression", // Name of the column containing IP expressions in the CSV files

  // --- HELPER FUNCTIONS ---
  // Converts IPv4 string to integer for range math
  IPv4ToInt = (ip as text) as number =>
    let parts = Text.Split(ip, "."), nums = List.Transform(parts, each Number.FromText(_)),
        value = (((nums{0} * 256 + nums{1}) * 256 + nums{2}) * 256 + nums{3})
    in value,
  // Converts integer back to IPv4 string
  IntToIPv4 = (int as number) as text =>
    let o1 = Number.IntegerDivide(int, 16777216), r1 = Number.Mod(int, 16777216),
        o2 = Number.IntegerDivide(r1, 65536), r2 = Number.Mod(r1, 65536),
        o3 = Number.IntegerDivide(r2, 256), o4 = Number.Mod(r2, 256)
    in Text.Combine({Text.From(o1), Text.From(o2), Text.From(o3), Text.From(o4)}, "."),
  // Parses an IP expression (single IP, dash range, or CIDR) into start/end integer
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
  // Extracts metadata (ExportDate, Server, Connector) from file name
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
  // Load files from local or SharePoint source
  Files = if SourceType = "Local"
    then Folder.Files(FolderPathParam)
    else SharePoint.Files(SharePointSiteUrl),
  // Filter files by folder path (for SharePoint, filter by FolderPathParam)
  FilesFiltered = if SourceType = "Local"
    then Files
    else Table.SelectRows(Files, each Text.Contains([Folder Path], FolderPathParam)),
  // Filter files by date if ExportDateParam is set
  Filtered = if ExportDateParam <> null
    then Table.SelectRows(FilesFiltered, each Text.StartsWith([Name], ExportDateParam) and Text.Contains([Name], "IPRangeExport.csv") and not Text.Contains(Text.Lower([Name]), "anonymous") and Text.Contains([Name], "-Relay-"))
    else Table.SelectRows(FilesFiltered, each Text.Contains([Name], "IPRangeExport.csv") and not Text.Contains(Text.Lower([Name]), "anonymous") and Text.Contains([Name], "-Relay-")),
  // Parse metadata from file names
  WithMeta = Table.AddColumn(Filtered, "Meta", each try ParseFileName([Name]) otherwise null),
  // Filter out files with invalid metadata
  WithValidMeta = Table.SelectRows(WithMeta, each [Meta] <> null and Record.HasFields([Meta], "ExportDate") and [Meta][ExportDate] <> null and [Meta][ExportDate] <> ""),
  // Expand metadata columns
  ExpandedMeta = Table.ExpandRecordColumn(WithValidMeta, "Meta", {"ExportDate", "Server", "Connector"}),
  // Filter out rows with missing metadata fields
  ExpandedMetaFiltered = Table.SelectRows(ExpandedMeta, each Record.FieldNames(_) <> null and List.Count(Record.FieldNames(_)) > 0),
  // Read CSV rows from each file, normalize types, and add metadata columns
  CsvRows = Table.AddColumn(ExpandedMetaFiltered, "Rows", (parent) => let
      csv = if SourceType = "Local"
        then Csv.Document(File.Contents(parent[Folder Path] & parent[Name]), [Delimiter=",", Encoding=65001, QuoteStyle=QuoteStyle.Csv])
        else Csv.Document(parent[Content], [Delimiter=",", Encoding=65001, QuoteStyle=QuoteStyle.Csv]),
      promoted = Table.PromoteHeaders(csv, [PromoteAllScalars=true]),
      typed = Table.TransformColumnTypes(promoted, {{IPColumnName, type text}}),
      withLine = Table.AddIndexColumn(typed, "LineNumber", 2, 1, Int64.Type), // Add line number for traceability
      parsed = Table.AddColumn(withLine, "Parsed", each try ParseExpression(Record.Field(_, IPColumnName)) otherwise null), // Parse IP expressions
      filtered = Table.SelectRows(parsed, each [Parsed] <> null), // Remove rows with invalid IPs
      expanded = Table.ExpandRecordColumn(filtered, "Parsed", {"StartInt", "EndInt"}), // Expand parsed IP range
      withMeta = Table.AddColumn(expanded, "ExportDate", (row) => parent[ExportDate]), // Add export date
      withMeta2 = Table.AddColumn(withMeta, "Server", (row) => parent[Server]), // Add server
      withMeta3 = Table.AddColumn(withMeta2, "Connector", (row) => parent[Connector]), // Add connector
      withPath = Table.AddColumn(withMeta3, "Folder Path", (row) => parent[Folder Path]), // Add folder path
      withName = Table.AddColumn(withPath, "Name", (row) => parent[Name]) // Add file name
    in withName),
  // Combine all rows from all files into a single table
  AllRows = Table.Combine(CsvRows[Rows]),
  // Select only relevant columns for further processing
  Normalized = Table.SelectColumns(AllRows, {IPColumnName, "StartInt", "EndInt", "ExportDate", "Server", "Connector", "Folder Path", "Name", "LineNumber"}),
  // Rename columns for clarity
  Renamed = Table.RenameColumns(Normalized, {{IPColumnName, "IP"}, {"Folder Path", "SourceFile"}, {"Name", "SourceFileName"}}),

  // --- 11-Consecutive Single IP Block Detection (merged from SingleIPsIn11ConsecutiveBlock.m) ---
  // Only True Single IPs (exclude ranges and CIDRs)
  OnlySingles = Table.SelectRows(Renamed, each [StartInt] = [EndInt] and not Text.Contains([IP], "-") and not Text.Contains([IP], "/")),

  // Find 11-Consecutive Blocks (using all StartInt values, including duplicates, for performance reasons)
  // Group by ExportDate, Server, Connector
  GroupedSingles = Table.Group(OnlySingles, {"ExportDate", "Server", "Connector"}, {"Rows", each _, type table}),
  // For each group, find all StartInt values that are part of a sequence of 11+ consecutive numbers
  // NOTE: Not using List.Distinct for performance reasons; this may include duplicate IPs in block detection.
  MarkedGroupsSingles = Table.TransformColumns(
    GroupedSingles,
    {"Rows", (tbl) =>
      let
        ints = tbl[StartInt],
        intSet = List.Transform(ints, each _),
        intSetTable = Table.FromList(intSet, Splitter.SplitByNothing(), {"Int"}),
        intSetList = intSetTable[Int],
        intSetHash = List.Buffer(intSetList),
        // For each number, if (n-1) is not in the set, start a sequence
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
        // For each start, count the length of the sequence
        SequenceBlocks = List.Transform(SequenceStarts, (start) =>
          let
            len = List.Count(List.Generate(()=>start, (x)=>List.Contains(intSetHash, x), (x)=>x+1)),
            block = List.Generate(()=>start, (x)=>List.Contains(intSetHash, x), (x)=>x+1)
          in [Start=start, Length=len, Block=block]
        ),
        // Get all numbers in blocks of length >= 11
        LongBlocks = List.Select(SequenceBlocks, each _[Length] >= 11),
        AllBlockInts = List.Combine(List.Transform(LongBlocks, each _[Block])),
        // Mark each row if its StartInt is in a long block
        AddBlockFlag = Table.AddColumn(tbl, "IsIn11ConsecutiveBlock", each List.Contains(AllBlockInts, [StartInt]), type logical)
      in AddBlockFlag
    }
  ),
  // Combine all groups back
  MarkedSingles = Table.Combine(MarkedGroupsSingles[Rows]),
  SinglesIn11ConsecutiveBlock = Table.SelectRows(MarkedSingles, each [IsIn11ConsecutiveBlock] = true),

  // --- OVERLAP DETECTION (SWEEP LINE) ---
  // Group rows by ExportDate and Server for comparison
  Grouped = Table.Group(Renamed, {"ExportDate", "Server"}, {{"Rows", each _, type table}}),
  // For each group, use sweep-line algorithm to detect overlapping IP ranges
  WithOverlaps = Table.AddColumn(Grouped, "Overlaps", each let
      tbl = [Rows],
      sorted = Table.Sort(tbl, {{"StartInt", Order.Ascending}, {"EndInt", Order.Ascending}}),
      rows = Table.ToRecords(sorted),
      seed = [Active = {}, Pairs = {}],
      folded = List.Accumulate(rows, seed, (state, current) =>
        let active = List.Select(state[Active], each _[EndInt] >= current[StartInt]), // Find active overlaps
            newPairs = List.Transform(active, (a) => [Primary = a, Secondary = current]), // Create overlap pairs
            newActive = List.Combine({active, {current}}),
            newPairsList = List.Combine({state[Pairs], newPairs})
        in [Active = newActive, Pairs = newPairsList]),
      pairs = folded[Pairs]
    in pairs),

  // --- IDENTICALS ACROSS CONNECTORS ---
  // Group rows by ExportDate, Server, StartInt, EndInt to find identical IP ranges
  IdenticalGroups = Table.Group(Renamed, {"ExportDate", "Server", "StartInt", "EndInt"}, {{"Rows", each _, type table}}),
  // For each identical group, create all unique connector pairs (excluding self-pairs, unordered)
  IdenticalPairs = List.Combine(
    List.Transform(IdenticalGroups[Rows], (tbl) =>
      let recs = Table.ToRecords(tbl) in
        if List.Count(recs) > 1 then
          let
            pairs = List.Transform(recs, (r1) => List.Transform(recs, (r2) => if r1[Connector] <> r2[Connector] then [Primary = r1, Secondary = r2] else null)),
            flatPairs = List.RemoveNulls(List.Combine(pairs)),
            // Deduplicate unordered pairs: only keep (A,B) if (A < B) lexically
            deduped = List.Select(flatPairs, (p) => p[Primary][Connector] < p[Secondary][Connector])
          in deduped
        else {}
    )
  ),

  // --- COMBINE RESULTS ---
  // Merge overlap and identical pairs into a single list
  OverlapPairs = List.Combine(WithOverlaps[Overlaps]), // All overlap pairs
  AllPairs = List.Combine({OverlapPairs, IdenticalPairs}), // All pairs
  CleanPairs = List.Select(AllPairs, each _ <> null and Value.Is(_, type record)), // Remove nulls
  TablePairs = Table.FromRecords(CleanPairs), // Convert to table
  FilteredPairs = Table.SelectRows(TablePairs, each [Primary] <> null and [Secondary] <> null), // Remove incomplete pairs
  ExpandPrimary = Table.ExpandRecordColumn(FilteredPairs, "Primary", {"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","SourceFileName","LineNumber"}, {"PrimaryIP","Primary_StartInt","Primary_EndInt","Primary_ExportDate","Primary_Server","Primary_Connector","Primary_SourceFile","Primary_SourceFileName","Primary_LineNumber"}), // Expand primary
  ExpandSecondary = Table.ExpandRecordColumn(ExpandPrimary, "Secondary", {"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","SourceFileName","LineNumber"}, {"SecondaryIP","Secondary_StartInt","Secondary_EndInt","Secondary_ExportDate","Secondary_Server","Secondary_Connector","Secondary_SourceFile","Secondary_SourceFileName","Secondary_LineNumber"}), // Expand secondary

// --- SMALL RANGE LOGIC (DASH-RANGES ONLY) ---
// Add columns to flag small dash-ranges (<11 IPs)
AddPrimaryRangeSize = Table.AddColumn(ExpandSecondary, "Primary_RangeSize", each if Text.Contains([PrimaryIP], "-") then [Primary_EndInt] - [Primary_StartInt] + 1 else null, Int64.Type), // Calculate primary range size
AddPrimaryIsSmall = Table.AddColumn(AddPrimaryRangeSize, "Primary_IsSmallRange", each if [Primary_RangeSize] <> null and [Primary_RangeSize] < 11 then true else false, type logical), // Flag small primary ranges
AddSecondaryRangeSize = Table.AddColumn(AddPrimaryIsSmall, "Secondary_RangeSize", each if Text.Contains([SecondaryIP], "-") then [Secondary_EndInt] - [Secondary_StartInt] + 1 else null, Int64.Type), // Calculate secondary range size
AddSecondaryIsSmall = Table.AddColumn(AddSecondaryRangeSize, "Secondary_IsSmallRange", each if [Secondary_RangeSize] <> null and [Secondary_RangeSize] < 11 then true else false, type logical), // Flag small secondary ranges

// Now add Relation column after small range columns exist
WithRelation = Table.AddColumn(AddSecondaryIsSmall, "Relation", each if [Primary_IsSmallRange] = true then "SmallRange" else if [Primary_StartInt] = [Secondary_StartInt] and [Primary_EndInt] = [Secondary_EndInt] and [Primary_Connector] <> [Secondary_Connector] then "Identical" else "Overlap"), // Add relation type

// Deduplicate unordered pairs (for overlaps and identicals)
// Add sorted columns for unordered deduplication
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
// Group by sorted fields to deduplicate unordered pairs
DedupedPairs = Table.Group(
    ExpandSorted,
    {"SortedIP", "SortedConnector", "SortedServer", "SortedExportDate"},
    {{"Row", each Table.FirstN(_,1){0}, type record}}
),
// Expand the grouped row back to columns
DedupedPairsExpanded = Table.ExpandRecordColumn(DedupedPairs, "Row", Table.ColumnNames(WithRelation)),
// --- Add hyperlink columns for PrimaryIP and SecondaryIP ---
AddLinks = Table.AddColumn(
    DedupedPairsExpanded,
    "PrimaryIP_Link",
    each
        let
          fileUrl = if SourceType = "SharePoint"
            then Text.Replace([Primary_SourceFile] & [Primary_SourceFileName], " ", "%20")
            else "file:///" & Text.Replace([Primary_SourceFile] & [Primary_SourceFileName], " ", "%20"),
          fileUrlEscaped = Text.Replace(fileUrl, "\\", "\\\\")
        in
	  fileUrlEscaped
),

AddLinks2 = Table.AddColumn(
    AddLinks,
    "SecondaryIP_Link",
    each
        let
          fileUrl = if SourceType = "SharePoint"
            then Text.Replace([Secondary_SourceFile] & [Secondary_SourceFileName], " ", "%20")
            else "file:///" & Text.Replace([Secondary_SourceFileName], " ", "%20"),
          fileUrlEscaped = Text.Replace(fileUrl, "\\", "\\\\")
        in
          fileUrlEscaped
),

// --- USER INPUT TABLE (for dynamic overlap detection) ---
// Create a table InputIPTable1 with a column [InputIP] (type text), e.g. from Enter Data or another source
// Add calculated columns for StartInt and EndInt using ParseExpression
InputIPTable1_WithParsed = Table.AddColumn(InputIPTable1, "Parsed", each try ParseExpression([InputIP]) otherwise [StartInt = null, EndInt = null]),
InputIPTable1_WithStart = Table.AddColumn(InputIPTable1_WithParsed, "StartInt", each [Parsed][StartInt]),
InputIPTable1_WithEnd = Table.AddColumn(InputIPTable1_WithStart, "EndInt", each [Parsed][EndInt]),
InputIPTable1_Final = Table.RemoveColumns(InputIPTable1_WithEnd, {"Parsed"}),

// --- USER INPUT OVERLAP CHECK (table-driven, supports multiple input IPs) ---
// For each row in InputIPTable1_Final, find overlaps in Renamed
UserOverlapResults = Table.SelectRows(
  Renamed,
  (row) =>
    List.AnyTrue(
      List.Transform(
        InputIPTable1_Final,
        (input) =>
          input[StartInt] <> null and input[EndInt] <> null and row[StartInt] <= input[EndInt] and row[EndInt] >= input[StartInt]
      )
    )
)

// Final output: return two separate tables for performance and clarity, plus user overlap results
in
[
  OverlapAndIdenticalPairs = AddLinks2,
  SinglesIn11ConsecutiveBlock = SinglesIn11ConsecutiveBlock,
  AllNormalizedIPs = Renamed,
  UserOverlapResults = UserOverlapResults
]