// =============================================
// File: PowerQuery-IdenticalMatchesOnly.m
// Purpose: Outputs only identical matches using sweep-line overlap detection, optimized for Power BI.
// Date: 2026-01-09
// Description:
//   - Loads local export files
//   - Uses sweep-line algorithm for overlap detection
//   - Outputs only identical matches
//   - Optimized for performance and reporting
// =============================================

// POWER BI IDENTICAL MATCHES ONLY - OPTIMIZED VERSION
// Uses sweep-line overlap detection, but outputs only identical matches

let
  // ========= PARAMETERS =========
  LocalFolderPath = "C:\Development\IPLookup\exports",
  FilterDate = "2025-12-17",
  FilterServer = "fdswv30900",
  FilterConnector = "",
  UseFilterDate = true,
  UseFilterServer = true,
  UseFilterConnector = false,
  UseSharePointSource = true,
  SharePointSiteUrl = "https://fda.sharepoint.com/sites/ODT-EaaS-Team",
  SharePointFolderFilter = "Shared Documents/Files Exported/Connector Export",
  IPColumnName = "Expression",
  MinSequenceLength = 11,
  MinRangeLength = 11,
  MaxOverlapRows = 2000,

  // ========= HELPERS =========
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

  ComputeOverlaps = (tbl as table) as table =>
    let
      Sorted = Table.Sort(tbl, {{"StartInt", Order.Ascending}, {"EndInt", Order.Ascending}}),
      Rows = Table.ToRecords(Sorted),
      Seed = [Active = {}, Pairs = {}],
      Folded = List.Accumulate(Rows, Seed, (state, current) =>
        let
          ActivePruned = List.Select(state[Active], each _[EndInt] >= current[StartInt]),
          NewPairs = List.Transform(ActivePruned, (a) => [Primary = a, Secondary = current]),
          NewActive = List.Combine({ActivePruned, {current}}),
          NewPairsList = List.Combine({state[Pairs], NewPairs})
        in
          [Active = NewActive, Pairs = NewPairsList]
      ),
      Pairs = Folded[Pairs],
      PairsTable = if List.Count(Pairs) = 0 then #table({"Primary","Secondary"}, {}) else Table.FromRecords(Pairs)
    in
      PairsTable,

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

  CombinedBuffered = Table.Buffer(CombinedTyped),
  CombinedDebug = Table.AddColumn(
    Table.SelectRows(CombinedTyped, each [IP] = "10.177.78.213"),
    "DebugStartEnd", each Text.From([StartInt]) & ", " & Text.From([EndInt]), type text),

  // ========= IDENTICAL MATCHES ONLY =========
  GroupedForOverlap = Table.Group(CombinedBuffered, {"ExportDate","Server"}, {{"Rows", each _, type table}}),
  WithPairs = Table.AddColumn(GroupedForOverlap, "Pairs", each ComputeOverlaps([Rows])),
    // Debug: Inspect raw pairs output from ComputeOverlaps
    WithPairsDebug = Table.AddColumn(WithPairs, "PairsRawDebug", each [Pairs]),
  PairsExpanded = Table.ExpandTableColumn(WithPairs, "Pairs", {"Primary","Secondary"}, {"Primary","Secondary"}),
      PairsExpandedFiltered = Table.SelectRows(PairsExpanded, each [Primary] <> null and [Secondary] <> null),
    PairsDebug = Table.AddColumn(PairsExpandedFiltered, "DebugPrimarySecondaryInts", each
      "Primary: " & (try Text.From([Primary][StartInt]) otherwise "null") & ", " & (try Text.From([Primary][EndInt]) otherwise "null") &
      " | Secondary: " & (try Text.From([Secondary][StartInt]) otherwise "null") & ", " & (try Text.From([Secondary][EndInt]) otherwise "null"), type text),
  // ...existing code...
  PrimaryExpanded = Table.ExpandRecordColumn(PairsExpandedFiltered, "Primary", {"IP","StartInt","EndInt","Connector","SourceFile","LineNumber"}, {"PrimaryIP","Primary_StartInt","Primary_EndInt","PrimaryConnector_rec","PrimaryFile","PrimaryLine"}),
  SecondaryExpanded = Table.ExpandRecordColumn(PrimaryExpanded, "Secondary", {"IP","StartInt","EndInt","Connector","SourceFile","LineNumber"}, {"SecondaryIP","Secondary_StartInt","Secondary_EndInt","SecondaryConnector_rec","SecondaryFile","SecondaryLine"}),
  OverlapsConnectorAssigned = Table.AddColumn(SecondaryExpanded, "PrimaryConnector", each [PrimaryConnector_rec], type text),
  OverlapsSecondaryConnectorAssigned = Table.AddColumn(OverlapsConnectorAssigned, "SecondaryConnector", each [SecondaryConnector_rec], type text),
  OverlapsDropTempConnectors = Table.RemoveColumns(OverlapsSecondaryConnectorAssigned, {"PrimaryConnector_rec", "SecondaryConnector_rec"}),
  OverlapsConnectorsDefaulted = Table.TransformColumns(OverlapsDropTempConnectors, {
    {"PrimaryConnector", each if _ = null or Text.Trim(_) = "" then "Default" else _, type text},
    {"SecondaryConnector", each if _ = null or Text.Trim(_) = "" then "Default" else _, type text}
  }),
  OverlapsTyped = Table.TransformColumnTypes(OverlapsConnectorsDefaulted, {
    {"Primary_StartInt", Int64.Type},
    {"Primary_EndInt", Int64.Type},
    {"Secondary_StartInt", Int64.Type},
    {"Secondary_EndInt", Int64.Type},
    {"PrimaryLine", Int64.Type},
    {"SecondaryLine", Int64.Type}
  }),
  // ...existing code...
  OverlapsWithType = Table.AddColumn(
    Table.AddColumn(
      OverlapsTyped,
      "PrimaryType",
      each
        let pe = [PrimaryIP] in
        if pe = null then "Unknown" else if Text.Contains(pe, "/") then "CIDR" else if Text.Contains(pe, "-") then "Range" else "Single",
      type text
    ),
    "SecondaryType",
    each
      let se = [SecondaryIP] in
      if se = null then "Unknown" else if Text.Contains(se, "/") then "CIDR" else if Text.Contains(se, "-") then "Range" else "Single",
    type text
  ),
  OverlapsWithCounts = Table.AddColumn(
    Table.AddColumn(
      Table.AddColumn(OverlapsWithType, "PrimaryIPCount", each [Primary_EndInt] - [Primary_StartInt] + 1, Int64.Type),
      "SecondaryIPCount", each [Secondary_EndInt] - [Secondary_StartInt] + 1, Int64.Type
    ),
    "Relation", each
      if [Primary_StartInt] = [Secondary_StartInt] and [Primary_EndInt] = [Secondary_EndInt] then "Identical" else
      if [Primary_StartInt] >= [Secondary_StartInt] and [Primary_EndInt] <= [Secondary_EndInt] then "PrimaryContainedInSecondary" else
      "PartialOverlap",
    type text
  ),
  OverlapsFiltered = Table.SelectRows(OverlapsWithCounts, each [Relation] = "Identical"),
  OverlapsWithBounds = Table.AddColumn(
    Table.AddColumn(
      OverlapsFiltered,
      "OverlapStart",
      each
        let s1 = [Primary_StartInt], s2 = [Secondary_StartInt], mx = List.Max({s1, s2})
        in if mx = null then null else IntToIPv4(mx),
      type text
    ),
    "OverlapEnd",
    each
      let e1 = [Primary_EndInt], e2 = [Secondary_EndInt], mn = List.Min({e1, e2})
      in if mn = null then null else IntToIPv4(mn),
    type text
  ),
  OverlapsWithLinks = Table.AddColumn(
    Table.AddColumn(
      OverlapsWithBounds,
      "PrimaryFileUrl",
      each
        let pf = [PrimaryFile]
        in if pf = null then null
           else if Text.StartsWith(pf, "http") then pf
           else "file:///" & Text.Replace(pf, "\\", "/"),
      type text
    ),
    "SecondaryFileUrl",
    each
      let sf = [SecondaryFile]
      in if sf = null then null
         else if Text.StartsWith(sf, "http") then sf
         else "file:///" & Text.Replace(sf, "\\", "/"),
    type text
  ),
  OverlapsWithPrimaryIPFixed =
    let
      WithFixedPrimaryIP = Table.AddColumn(
        OverlapsWithLinks,
        "PrimaryIP_Fixed",
        each if _[Primary_StartInt] <> null and _[Primary_EndInt] <> null then
                if _[Primary_StartInt] = _[Primary_EndInt] then IntToIPv4(_[Primary_StartInt])
                else IntToIPv4(_[Primary_StartInt]) & "-" & IntToIPv4(_[Primary_EndInt])
             else _[PrimaryIP],
        type text
      ),
      RemovedOldPrimaryIP = Table.RemoveColumns(WithFixedPrimaryIP, {"PrimaryIP"}),
      RenamedPrimaryIP = Table.RenameColumns(RemovedOldPrimaryIP, {{"PrimaryIP_Fixed", "PrimaryIP"}})
    in
      RenamedPrimaryIP,
  // Filter for identical matches only
  OverlapsIdenticalFinal =
    Table.AddColumn(
      Table.SelectRows(OverlapsWithPrimaryIPFixed, each [Primary_StartInt] = [Secondary_StartInt] and [Primary_EndInt] = [Secondary_EndInt]),
      "DebugPrimaryInts",
      each Text.From([Primary_StartInt]) & ", " & Text.From([Primary_EndInt]),
      type text
    ),

  // Guarantee PrimaryIP, PrimaryFile, PrimaryLine are set
  OverlapsWithPrimaryIP =
    Table.TransformColumns(
      Table.SelectRows(
        OverlapsIdenticalFinal,
        each [Primary_StartInt] <> null and [Primary_EndInt] <> null
      ),
      {
        {"PrimaryIP", each if [Primary_StartInt] = [Primary_EndInt] then IntToIPv4([Primary_StartInt])
            else IntToIPv4([Primary_StartInt]) & "-" & IntToIPv4([Primary_EndInt]), type text}
      }
    ),

  // Final filter to guarantee no nulls for PrimaryIP, PrimaryFile, or PrimaryLine
  OverlapsFinal = Table.SelectColumns(
    Table.SelectRows(
      OverlapsWithPrimaryIP,
      each [PrimaryIP] <> null and [PrimaryFile] <> null and [PrimaryLine] <> null
    ),
    {
      "ExportDate","Server","Relation","PrimaryConnector","PrimaryFile","PrimaryLine","PrimaryIP","PrimaryType","PrimaryIPCount",
      "SecondaryConnector","SecondaryFile","SecondaryLine","SecondaryIP","SecondaryType","SecondaryIPCount",
      "OverlapStart","OverlapEnd","Primary_StartInt","Primary_EndInt","Secondary_StartInt","Secondary_EndInt",
      "PrimaryFileUrl","SecondaryFileUrl"
    }
  )

in
  OverlapsFinal
