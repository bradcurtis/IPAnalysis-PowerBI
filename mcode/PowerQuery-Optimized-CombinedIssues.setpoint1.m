// =============================================
// File: PowerQuery-Optimized-CombinedIssues.setpoint1.m
// Purpose: Snapshot version with small range logic reintroduced for both Primary and Secondary.
// Date: 2026-01-09
// Description:
//   - Loads files from local folder
//   - Parses and normalizes IP expressions
//   - Detects small ranges and overlaps
//   - Snapshot of working version as of 2025-12-25
// =============================================

// Setpoint 1: PowerQuery-Optimized-CombinedIssues.m snapshot
// Date: 2025-12-25
// Description: Small range logic (dash-ranges only) reintroduced for both Primary and Secondary, with all other logic as in the current working version.

let
  // --- Parameters ---
  LocalFolderPath = "C:\Development\IPLookup\exports",
  IPColumnName = "Expression",

  // --- Helpers ---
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

  // --- Read & Normalize ---
  Files = Folder.Files(LocalFolderPath),
  Filtered = Table.SelectRows(Files, each Text.StartsWith([Name], "2025-12-17") and Text.Contains([Name], "IPRangeExport.csv") and not Text.Contains(Text.Lower([Name]), "anonymous") and Text.Contains([Name], "-Relay-")),
  WithMeta = Table.AddColumn(Filtered, "Meta", each try ParseFileName([Name]) otherwise null),
  WithValidMeta = Table.SelectRows(WithMeta, each [Meta] <> null and Record.HasFields([Meta], "ExportDate") and [Meta][ExportDate] <> null and [Meta][ExportDate] <> ""),
  ExpandedMeta = Table.ExpandRecordColumn(WithValidMeta, "Meta", {"ExportDate", "Server", "Connector"}),
  ExpandedMetaFiltered = Table.SelectRows(ExpandedMeta, each Record.FieldNames(_) <> null and List.Count(Record.FieldNames(_)) > 0),
  CsvRows = Table.AddColumn(ExpandedMetaFiltered, "Rows", (parent) => let
      csv = Csv.Document(File.Contents(parent[Folder Path] & parent[Name]), [Delimiter=",", Encoding=65001, QuoteStyle=QuoteStyle.Csv]),
      promoted = Table.PromoteHeaders(csv, [PromoteAllScalars=true]),
      typed = Table.TransformColumnTypes(promoted, {{IPColumnName, type text}}),
      withLine = Table.AddIndexColumn(typed, "LineNumber", 2, 1, Int64.Type),
      parsed = Table.AddColumn(withLine, "Parsed", each try ParseExpression(Record.Field(_, IPColumnName)) otherwise null),
      filtered = Table.SelectRows(parsed, each [Parsed] <> null),
      expanded = Table.ExpandRecordColumn(filtered, "Parsed", {"StartInt", "EndInt"}),
      withMeta = Table.AddColumn(expanded, "ExportDate", (row) => parent[ExportDate]),
      withMeta2 = Table.AddColumn(withMeta, "Server", (row) => parent[Server]),
      withMeta3 = Table.AddColumn(withMeta2, "Connector", (row) => parent[Connector]),
      withPath = Table.AddColumn(withMeta3, "Folder Path", (row) => parent[Folder Path]),
      withName = Table.AddColumn(withPath, "Name", (row) => parent[Name])
    in withName),
  AllRows = Table.Combine(CsvRows[Rows]),
  Normalized = Table.SelectColumns(AllRows, {IPColumnName, "StartInt", "EndInt", "ExportDate", "Server", "Connector", "Folder Path", "Name", "LineNumber"}),
  Renamed = Table.RenameColumns(Normalized, {{IPColumnName, "IP"}, {"Folder Path", "SourceFile"}, {"Name", "SourceFileName"}}),

  // --- Overlap Detection (Sweep Line) ---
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

  // --- Identicals Across Connectors ---
  IdenticalGroups = Table.Group(Renamed, {"ExportDate", "Server", "StartInt", "EndInt"}, {{"Rows", each _, type table}}),
  IdenticalPairs = List.Combine(
    List.Transform(IdenticalGroups[Rows], (tbl) =>
      let recs = Table.ToRecords(tbl) in
        if List.Count(recs) > 1 then
          List.Combine(List.Transform(recs, (r1) => List.Transform(recs, (r2) => if r1[Connector] <> r2[Connector] then [Primary = r1, Secondary = r2] else null)))
        else {}
    )
  ),

  // --- Combine Results ---
  OverlapPairs = List.Combine(WithOverlaps[Overlaps]),
  AllPairs = List.Combine({OverlapPairs, IdenticalPairs}),
  CleanPairs = List.Select(AllPairs, each _ <> null and Value.Is(_, type record)),
  TablePairs = Table.FromRecords(CleanPairs),
  FilteredPairs = Table.SelectRows(TablePairs, each [Primary] <> null and [Secondary] <> null),
  WithRelation = Table.AddColumn(FilteredPairs, "Relation", each if [Primary][StartInt] = [Secondary][StartInt] and [Primary][EndInt] = [Secondary][EndInt] and [Primary][Connector] <> [Secondary][Connector] then "Identical" else "Overlap"),
  ExpandPrimary = Table.ExpandRecordColumn(WithRelation, "Primary", {"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","SourceFileName","LineNumber"}, {"PrimaryIP","Primary_StartInt","Primary_EndInt","Primary_ExportDate","Primary_Server","Primary_Connector","Primary_SourceFile","Primary_SourceFileName","Primary_LineNumber"}),
  ExpandSecondary = Table.ExpandRecordColumn(ExpandPrimary, "Secondary", {"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","SourceFileName","LineNumber"}, {"SecondaryIP","Secondary_StartInt","Secondary_EndInt","Secondary_ExportDate","Secondary_Server","Secondary_Connector","Secondary_SourceFile","Secondary_SourceFileName","Secondary_LineNumber"}),

  // --- Small Range Logic (Dash-Ranges Only) ---
  AddPrimaryRangeSize = Table.AddColumn(ExpandSecondary, "Primary_RangeSize", each if Text.Contains([PrimaryIP], "-") then [Primary_EndInt] - [Primary_StartInt] + 1 else null, Int64.Type),
  AddPrimaryIsSmall = Table.AddColumn(AddPrimaryRangeSize, "Primary_IsSmallRange", each if [Primary_RangeSize] <> null and [Primary_RangeSize] < 11 then true else false, type logical),
  AddSecondaryRangeSize = Table.AddColumn(AddPrimaryIsSmall, "Secondary_RangeSize", each if Text.Contains([SecondaryIP], "-") then [Secondary_EndInt] - [Secondary_StartInt] + 1 else null, Int64.Type),
  AddSecondaryIsSmall = Table.AddColumn(AddSecondaryRangeSize, "Secondary_IsSmallRange", each if [Secondary_RangeSize] <> null and [Secondary_RangeSize] < 11 then true else false, type logical)
in
  AddSecondaryIsSmall
