// =============================================
// File: PowerQuery-LocalTest-CombinedIssues.m
// Purpose: Shows both consecutive singles and overlaps in one report for local file testing in Power BI.
// Date: 2026-01-09
// Description:
//   - Loads local export files
//   - Parses and normalizes IP expressions
//   - Detects consecutive singles and overlaps
//   - Combines results for comprehensive analysis
// =============================================

// POWER BI COMBINED ISSUES - LOCAL FILE TEST
// Shows both consecutive singles and overlaps in one report

let
  // ========= PARAMETERS =========
  LocalFolderPath = "C:\Development\IPLookup\exports",
  FilterDate = "2025-12-17",              // e.g., 2025-12-17
  FilterServer = "fdswv30900",            // e.g., fdswv30900
  FilterConnector = "",                   // Empty = all connectors
  UseFilterDate = false,                    // Toggle date filtering
  UseFilterServer = false,                  // Toggle server filtering
  UseFilterConnector = false,              // Toggle connector filtering
  UseSharePointSource = false,             // Toggle pulling from SharePoint instead of local folder
  SharePointSiteUrl = "https://fda.sharepoint.com/sites/ODT-EaaS-Team", // SharePoint site URL
  SharePointFolderFilter = "Shared Documents/Files Exported/Connector Export", // Folder filter inside SharePoint
  MinSequenceLength = 11,                 // Minimum consecutive IPs to report
  MinRangeLength = 11,                    // Flag ranges shorter than this (but >1)
  MaxOverlapRows = 2000,                  // Limit overlaps to avoid slowdowns

  // ========= HELPERS =========
  // CIDR Block Size Lookup - Direct index access (much faster than table lookup)
  // Index = prefix length, Value = block size
  // Sparse array: only contains entries for prefixes that exist in data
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

  // NOTE: Parsing does per-row IPv4ToInt conversions; keep expressions pre-cleaned and avoid re-parsing upstream to limit cost.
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
            // Direct record field access - O(1) lookup instead of Table.SelectRows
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

  // NOTE: This normalizes each CSV with per-row parsing; run once per file and keep results buffered to avoid repeated scans.
  NormalizeCsvTable = (filePath as text, exportDate as text, server as text, connector as text) as table =>
    let
      Csv          = Csv.Document(File.Contents(filePath), [Delimiter=",", Encoding=65001, QuoteStyle=QuoteStyle.Csv]),
      Promoted     = Table.PromoteHeaders(Csv, [PromoteAllScalars=true]),
      Typed        = Table.TransformColumnTypes(Promoted, {{"Expression", type text}}),
      WithLineNum  = Table.AddIndexColumn(Typed, "LineNumber", 2, 1, Int64.Type),
      WithParsed   = Table.AddColumn(WithLineNum, "Parsed", each try ParseExpression([Expression]) otherwise null),
      Filtered     = Table.SelectRows(WithParsed, each [Parsed] <> null),
      Expanded     = Table.ExpandRecordColumn(Filtered, "Parsed", {"StartInt", "EndInt"}, {"StartInt", "EndInt"}),
      TypedInts    = Table.TransformColumnTypes(Expanded, {{"StartInt", Int64.Type}, {"EndInt", Int64.Type}}),
      ValidInts    = Table.SelectRows(TypedInts, each [StartInt] <> null and [EndInt] <> null),
      WithMeta     = Table.AddColumn(
                      Table.AddColumn(
                        Table.AddColumn(
                          Table.AddColumn(ValidInts, "ExportDate", each exportDate, type text),
                          "Server",   each server,   type text
                        ),
                        "Connector", each connector, type text
                      ),
                      "SourceFile", each filePath, type text
                    ),
      Reordered    = Table.SelectColumns(WithMeta, {"Expression","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","LineNumber"})
    in
      Reordered,

  // ========= INGEST FROM LOCAL OR SHAREPOINT =========
  SourceRaw = if UseSharePointSource
              then SharePoint.Files(SharePointSiteUrl, [ApiVersion=15])
              else Folder.Files(LocalFolderPath),

  Source = if UseSharePointSource
           then Table.SelectRows(SourceRaw, each Text.Contains([Folder Path], SharePointFolderFilter))
           else SourceRaw,
  
  FilteredFiles = 
    let
      Base = Table.SelectRows(
        Source,
        each Text.Contains([Name], "IPRangeExport.csv") and 
             not Text.Contains([Name], "Anonymous") and
             Text.Contains([Name], "-Relay-")
      ),
      WithDate = if UseFilterDate and FilterDate <> "" then Table.SelectRows(Base, each Text.Contains([Name], FilterDate)) else Base,
      WithServer = if UseFilterServer and FilterServer <> "" then Table.SelectRows(WithDate, each Text.Contains([Name], FilterServer)) else WithDate,
      WithConnector = if UseFilterConnector and FilterConnector <> "" then Table.SelectRows(WithServer, each Text.Contains([Name], "-" & FilterConnector & "-")) else WithServer
    in
      WithConnector,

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

  FilteredMeta = if FilterConnector <> "" then Table.SelectRows(WithParsedMeta, each [ParsedConnector] = FilterConnector) else WithParsedMeta,

  Normalized = Table.AddColumn(
    FilteredMeta,
    "NormalizedRows",
    each try NormalizeCsvTable([Folder Path] & [Name], [ParsedDate], [ParsedServer], [ParsedConnector]) otherwise Table.FromRecords({})
  ),

  Combined = Table.ExpandTableColumn(
    Table.SelectColumns(Normalized, {"NormalizedRows"}),
    "NormalizedRows",
    {"Expression","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","LineNumber"}
  ),
  
  // Ensure integer columns maintain their types after expansion
  CombinedTyped = Table.TransformColumnTypes(Combined, {
    {"StartInt", Int64.Type},
    {"EndInt", Int64.Type},
    {"LineNumber", Int64.Type}
  }),

  // Buffer once to avoid re-scanning for each overlap row
  CombinedBuffered = Table.Buffer(CombinedTyped),

  // ========= PART 1: CONSECUTIVE SINGLES =========
  WithLen = Table.AddColumn(CombinedBuffered, "RangeLen", each [EndInt] - [StartInt] + 1, Int64.Type),
  Singles = Table.SelectRows(WithLen, each [RangeLen] = 1),
  SmallRanges = Table.SelectRows(WithLen, each [RangeLen] > 1 and [RangeLen] < MinRangeLength),
  SinglesDedup = Table.Distinct(Singles, {"ExportDate","Server","Connector","StartInt"}),

  SinglesGrouped = Table.Group(SinglesDedup, {"ExportDate","Server","Connector"}, {{"Rows", each _, type table}}),
  WithSequences = Table.AddColumn(SinglesGrouped, "Sequences", each
    let
      rows = [Rows],
      Sorted = Table.Sort(rows, {{"StartInt", Order.Ascending}}),
      Indexed = Table.AddIndexColumn(Sorted, "Idx", 0, 1, Int64.Type),
      WithKey = Table.AddColumn(Indexed, "Key", each Number.From([StartInt]) - Number.From([Idx]), Int64.Type),
      Grouped = Table.Group(WithKey, {"Key"}, {
        {"Count", each Table.RowCount(_), Int64.Type},
        {"MinIP", each List.Min([StartInt]), Int64.Type},
        {"MaxIP", each List.Max([StartInt]), Int64.Type}
      }),
      Filtered = Table.SelectRows(Grouped, each [Count] >= MinSequenceLength),
      WithRange = Table.AddColumn(
        Table.AddColumn(
          Table.AddColumn(Filtered, "SequenceLength", each [Count], Int64.Type),
          "StartIP", each IntToIPv4([MinIP]), type text
        ),
        "EndIP", each IntToIPv4([MaxIP]), type text
      ),
      Final = Table.SelectColumns(WithRange, {"StartIP","EndIP","SequenceLength"})
    in
      Final
  ),

  SequencesExpanded = Table.ExpandTableColumn(WithSequences, "Sequences", {"StartIP","EndIP","SequenceLength"}),

  // Transform to standard columns
  ConsecutiveIssues = Table.AddColumn(
    Table.AddColumn(
      Table.AddColumn(
        Table.AddColumn(
          SequencesExpanded,
          "IssueType", each "ConsecutiveSingles", type text
        ),
        "PrimaryExpression", each [StartIP] & "-" & [EndIP], type text
      ),
      "SecondaryExpression", each null, type text
    ),
    "Description", each "Consolidate " & Text.From([SequenceLength]) & " consecutive single IPs into one range", type text
  ),

  ConsecutivesFinal = Table.AddColumn(
    Table.AddColumn(
      Table.AddColumn(
        Table.AddColumn(
          Table.AddColumn(
            Table.SelectColumns(ConsecutiveIssues, {
              "ExportDate","Server","Connector","IssueType","PrimaryExpression","SecondaryExpression","Description","SequenceLength"
            }),
            "Relation", each "ConsecutiveSingles", type text
          ),
          "PrimaryConnector", each if [Connector] = null or Text.Trim([Connector]) = "" then "Default" else [Connector], type text
        ),
        "PrimaryFile", each null, type text
      ),
      "PrimaryLine", each null, Int64.Type
    ),
    "PrimaryType", each "Range", type text
  ),

  ConsecutivesWithIPCount = Table.AddColumn(
    ConsecutivesFinal,
    "PrimaryIPCount",
    each try [SequenceLength] otherwise null,
    Int64.Type
  ),

  // Drop any malformed consecutive rows (e.g., missing PrimaryExpression)
  ConsecutivesFiltered = Table.SelectRows(ConsecutivesWithIPCount, each [PrimaryExpression] <> null and [PrimaryExpression] <> ""),

  // Flag small ranges (length >1 and < MinRangeLength)
  SmallRangeIssues = Table.AddColumn(
    Table.AddColumn(
      Table.AddColumn(
        Table.AddColumn(
          Table.AddColumn(
            Table.AddColumn(
              Table.AddColumn(
                Table.AddColumn(
                  Table.AddColumn(
                    Table.AddColumn(
                      Table.AddColumn(
                        Table.SelectColumns(SmallRanges, {
                          "ExportDate","Server","Connector","SourceFile","LineNumber","StartInt","EndInt","RangeLen"
                        }),
                        "Relation", each "SmallRange", type text
                      ),
                      "PrimaryConnector", each if [Connector] = null or Text.Trim([Connector]) = "" then "Default" else [Connector], type text
                    ),
                    "PrimaryFile", each [SourceFile], type text
                  ),
                  "PrimaryLine", each [LineNumber], Int64.Type
                ),
                "PrimaryType", each "Range", type text
              ),
              "PrimaryExpression", each if [StartInt] <> null and [EndInt] <> null then IntToIPv4([StartInt]) & "-" & IntToIPv4([EndInt]) else null, type text
            ),
            "SecondaryConnector", each null, type text
          ),
          "SecondaryFile", each null, type text
        ),
        "SecondaryLine", each null, Int64.Type
      ),
      "SecondaryType", each null, type text
    ),
    "SecondaryExpression", each null, type text
  ),

  SmallRangeIssuesSafe = Table.RemoveRowsWithErrors(SmallRangeIssues),

  SmallRangeSelected = Table.SelectColumns(SmallRangeIssuesSafe, {
    "Relation","PrimaryConnector","PrimaryFile","PrimaryLine","PrimaryExpression","PrimaryType",
    "SecondaryConnector","SecondaryFile","SecondaryLine","SecondaryExpression","SecondaryType",
    "RangeLen","EndInt","StartInt"
  }, MissingField.UseNull),

  SmallRangeWithCounts = Table.AddColumn(SmallRangeSelected, "PrimaryIPCount", each try [RangeLen] otherwise null, Int64.Type),
  SmallRangeWithSecondaryCount = Table.AddColumn(SmallRangeWithCounts, "SecondaryIPCount", each null, Int64.Type),
  SmallRangeWithGap = Table.AddColumn(SmallRangeWithSecondaryCount, "Gap", each null, type number),
  SmallRangeWithOverlapStart = Table.AddColumn(SmallRangeWithGap, "OverlapStart", each null, type text),
  SmallRangeFinal = Table.AddColumn(SmallRangeWithOverlapStart, "OverlapEnd", each null, type text),

  SmallRangeFinalTyped = Table.TransformColumnTypes(SmallRangeFinal, {
    {"EndInt", Int64.Type},
    {"StartInt", Int64.Type}
  }),

  SmallRangeFinalPadded = Table.AddColumn(
    Table.AddColumn(
      SmallRangeFinalTyped,
      "Secondary_StartInt", each null, type number
    ),
    "Secondary_EndInt", each null, type number
  ),

  // ========= PART 2: OVERLAPS =========
  // Capture primary values before nesting to avoid column confusion
  CombinedRenamed = Table.RenameColumns(CombinedBuffered, {
    {"StartInt", "Primary_StartInt"},
    {"EndInt", "Primary_EndInt"},
    {"Expression", "Primary_Expression"}
  }),
  
  // Explicitly retype after rename to ensure types are preserved
  CombinedWithPrimaryCapture = Table.TransformColumnTypes(CombinedRenamed, {
    {"Primary_StartInt", Int64.Type},
    {"Primary_EndInt", Int64.Type},
    {"LineNumber", Int64.Type}
  }),
  
  // DEBUG: Check if Primary_EndInt is correct before creating overlaps
  // had many issues with type conversion losing Int64 precision
  //TODO: help with this further if needed
  // NOTE: WithOverlaps nests a per-row Table.SelectRows over CombinedBuffered (quadratic in worst case). Reduce MaxOverlapRows or pre-filter if this becomes slow.
  DebugBeforeOverlaps = Table.AddColumn(CombinedWithPrimaryCapture, "DEBUG_BeforeOverlaps_EndInt", each [Primary_EndInt], Int64.Type),
  
  WithOverlaps = Table.AddColumn(DebugBeforeOverlaps, "Overlaps", each
    let
      current = _,
      candidates = Table.SelectRows(CombinedBuffered, each
        [ExportDate] = current[ExportDate] and
        [Server] = current[Server] and
        // Allow cross-connector overlaps
        not ([SourceFile] = current[SourceFile] and [LineNumber] = current[LineNumber]) and
        [StartInt] <= current[Primary_EndInt] and [EndInt] >= current[Primary_StartInt]
      ),
      WithRelation = Table.AddColumn(candidates, "Relation", each
        if [StartInt] = current[Primary_StartInt] and [EndInt] = current[Primary_EndInt] then "Identical"
        else if [StartInt] >= current[Primary_StartInt] and [EndInt] <= current[Primary_EndInt] then "SecondaryContainedInPrimary"
        else if current[Primary_StartInt] >= [StartInt] and current[Primary_EndInt] <= [EndInt] then "PrimaryContainedInSecondary"
        else "PartialOverlap"
      )
    in
      WithRelation
  ),

  OverlapsExpanded = Table.ExpandTableColumn(
    WithOverlaps,
    "Overlaps",
    {"Expression","StartInt","EndInt","Connector","SourceFile","LineNumber","Relation"},
    {"Secondary_Expression","Secondary_StartInt","Secondary_EndInt","Secondary_Connector","Secondary_SourceFile","Secondary_LineNumber","Relation"}
  ),
  
  // Ensure expanded integer columns maintain their types
  OverlapsTyped = Table.TransformColumnTypes(OverlapsExpanded, {
    {"Primary_StartInt", Int64.Type},
    {"Primary_EndInt", Int64.Type},
    {"Secondary_StartInt", Int64.Type},
    {"Secondary_EndInt", Int64.Type},
    {"Secondary_LineNumber", Int64.Type}
  }),
  
  // DEBUG: Capture values immediately after expansion
  // Conversion issues seen here, need way to keep this fast
  DebugCapture = Table.AddColumn(
    Table.AddColumn(
      OverlapsTyped,
      "DEBUG_RawPrimary_Start", each [Primary_StartInt], type number
    ),
    "DEBUG_RawPrimary_End", each [Primary_EndInt], type number
  ),

  UniqueOverlaps = Table.SelectRows(DebugCapture, each
    [SourceFile] < [Secondary_SourceFile] or
    ([SourceFile] = [Secondary_SourceFile] and [LineNumber] < [Secondary_LineNumber])
  ),

  LimitedOverlaps = Table.FirstN(UniqueOverlaps, MaxOverlapRows),

  // Transform to standard columns
  OverlapIssues = Table.AddColumn(
    Table.AddColumn(
      Table.AddColumn(
        Table.AddColumn(
          Table.AddColumn(
            Table.AddColumn(
              Table.AddColumn(
                Table.AddColumn(
                  Table.AddColumn(
                    Table.AddColumn(
                      Table.AddColumn(
                        Table.AddColumn(
                          Table.RenameColumns(LimitedOverlaps, {{"Relation", "IssueType"}}),
                          "PrimaryConnector", each if [Connector] = null or Text.Trim([Connector]) = "" then "Default" else [Connector], type text
                        ),
                        "PrimaryFile", each [SourceFile], type text
                      ),
                      "PrimaryLine", each [LineNumber], Int64.Type
                    ),
                    "PrimaryType", each 
                      if Text.Contains([Primary_Expression], "/") then "CIDR"
                      else if Text.Contains([Primary_Expression], "-") then "Range"
                      else "Single",
                    type text
                  ),
                  "Debug_Primary_EndInt", each [Primary_EndInt], type number
                ),
                "Debug_Primary_StartInt", each [Primary_StartInt], type number
              ),
              "PrimaryIPCount", each [Primary_EndInt] - [Primary_StartInt] + 1, Int64.Type
            ),
            "SecondaryConnector", each if [Secondary_Connector] = null or Text.Trim([Secondary_Connector]) = "" then "Default" else [Secondary_Connector], type text
          ),
          "SecondaryFile", each [Secondary_SourceFile], type text
        ),
        "SecondaryLine", each [Secondary_LineNumber], Int64.Type
      ),
      "SecondaryType", each 
        if Text.Contains([Secondary_Expression], "/") then "CIDR"
        else if Text.Contains([Secondary_Expression], "-") then "Range"
        else "Single",
      type text
    ),
    "SecondaryIPCount", each [Secondary_EndInt] - [Secondary_StartInt] + 1, Int64.Type
  ),

  WithOverlapDetails = Table.AddColumn(
    Table.AddColumn(
      Table.AddColumn(
        OverlapIssues,
        "Gap", each null, type number
      ),
      "OverlapStart", each 
        if [Primary_StartInt] <> null and [Secondary_StartInt] <> null 
        then IntToIPv4(List.Max({[Primary_StartInt], [Secondary_StartInt]})) 
        else null, 
      type text
    ),
    "OverlapEnd", each 
      if [Primary_EndInt] <> null and [Secondary_EndInt] <> null 
      then IntToIPv4(List.Min({[Primary_EndInt], [Secondary_EndInt]})) 
      else null, 
    type text
  ),

  OverlapsFinal = Table.SelectColumns(WithOverlapDetails, {
    "IssueType","PrimaryConnector","PrimaryFile","PrimaryLine","Primary_Expression","PrimaryType",
    "DEBUG_RawPrimary_Start","DEBUG_RawPrimary_End","Debug_Primary_StartInt","Debug_Primary_EndInt","PrimaryIPCount",
    "SecondaryConnector","SecondaryFile","SecondaryLine","Secondary_Expression","SecondaryType","SecondaryIPCount",
    "Gap","OverlapStart","OverlapEnd","Primary_StartInt","Primary_EndInt","Secondary_StartInt","Secondary_EndInt"
  }),

  // Rename columns to standard names
  OverlapsRenamed = Table.RenameColumns(OverlapsFinal, {
    {"IssueType", "Relation"},
    {"Primary_Expression", "PrimaryExpression"},
    {"Secondary_Expression", "SecondaryExpression"},
    {"Primary_StartInt", "StartInt"},
    {"Primary_EndInt", "EndInt"}
  }),

  // ========= COMBINE BOTH ISSUE TYPES =========
  // Add missing columns to consecutive singles to match overlap structure
  ConsecutivesStandardized = Table.AddColumn(
    Table.AddColumn(
      Table.AddColumn(
        Table.AddColumn(
          Table.AddColumn(
            Table.AddColumn(
              ConsecutivesFiltered,
              "SecondaryConnector", each null, type text
            ),
            "SecondaryFile", each null, type text
          ),
          "SecondaryLine", each null, Int64.Type
        ),
        "SecondaryType", each null, type text
      ),
      "SecondaryIPCount", each null, Int64.Type
    ),
    "Gap", each null, type number
  ),

  ConsecutivesWithOverlap = Table.AddColumn(
    Table.AddColumn(
      Table.AddColumn(
        Table.AddColumn(
          Table.AddColumn(
            Table.AddColumn(
              ConsecutivesStandardized,
              "OverlapStart", each null, type text
            ),
            "OverlapEnd", each null, type text
          ),
          "StartInt", each null, type number
        ),
        "EndInt", each null, type number
      ),
      "Secondary_StartInt", each null, type number
    ),
    "Secondary_EndInt", each null, type number
  ),

  ConsecutivesFinalCols = Table.SelectColumns(ConsecutivesWithOverlap, {
    "Relation","PrimaryConnector","PrimaryFile","PrimaryLine","PrimaryExpression","PrimaryType","PrimaryIPCount",
    "SecondaryConnector","SecondaryFile","SecondaryLine","SecondaryExpression","SecondaryType","SecondaryIPCount",
    "Gap","OverlapStart","OverlapEnd","StartInt","EndInt","Secondary_StartInt","Secondary_EndInt"
  }),

  AllIssues = Table.Combine({ConsecutivesFinalCols, SmallRangeFinalPadded, OverlapsRenamed}),

  Sorted = Table.Sort(AllIssues, {
    {"Relation", Order.Ascending},
    {"PrimaryConnector", Order.Ascending},
    {"PrimaryLine", Order.Ascending}
  })

in
  Sorted
