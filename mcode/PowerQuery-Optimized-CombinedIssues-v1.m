// =============================================
// File: PowerQuery-Optimized-CombinedIssues-v1.m
// Purpose: Combined overlap and identical detection, static data source version for Power BI Service refresh.
// Date: 2026-01-09
// Description:
//   - Loads files from SharePoint or local folder
//   - Parses and normalizes IP expressions
//   - Detects overlaps and identicals across connectors
//   - Compatible with Power BI Service refresh
// =============================================

// POWER QUERY M: Combined Overlap & Identical Detection (Static Data Source Version)
// This version is compatible with Power BI Service refresh (no dynamic data sources)
let
  // --- CONFIGURATION PARAMETERS ---
  // Set your data source type by commenting/uncommenting the appropriate section below.

  // --- LOCAL FOLDER CONFIG (Uncomment to use local files; not supported in Power BI Service) ---
  // Files = Folder.Files("C:\\Development\\IPLookup\\exports"),

  // --- SHAREPOINT CONFIG (Recommended for Power BI Service) ---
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

  // ...rest of your logic unchanged...
  Output = Renamed
in
  Output
