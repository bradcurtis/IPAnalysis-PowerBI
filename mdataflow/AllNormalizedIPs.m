// =============================================
// File: AllNormalizedIPs.m
// Purpose: Normalizes IPs, ranges, and CIDR blocks into StartInt and EndInt columns for analysis.
// Date: 2026-01-09
// Description:
//   - Loads files from SharePoint folder
//   - Parses IP expressions (single, range, CIDR)
//   - Extracts metadata from filenames
//   - Outputs normalized table for downstream queries
// =============================================

// --- CONFIGURATION PARAMETERS ---
// Files: SharePoint source for exported connector files
// FolderPathParam: SharePoint folder path
// ExportDateParam: Optional filter for export date
// IPColumnName: Column containing IP expressions
let
  Files = SharePoint.Files("https://fda.sharepoint.com/sites/ODT-EaaS-Team"),
  FolderPathParam = "Shared Documents/Files Exported/Connector Export", // SharePoint folder path
  ExportDateParam = null, // Set to a date string (e.g. "2025-12-17") to filter, or null for all dates
  IPColumnName = "Expression", // Name of the column containing IP expressions in the CSV files

  // --- HELPER FUNCTIONS ---
  // IPv4ToInt: Converts IPv4 string to integer
  IPv4ToInt = (ip as text) as number =>
    let parts = Text.Split(ip, "."), nums = List.Transform(parts, each Number.FromText(_)),
        value = (((nums{0} * 256 + nums{1}) * 256 + nums{2}) * 256 + nums{3})
    in value,
  // ParseExpression: Parses IP expression into start/end integer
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
  // ParseFileName: Extracts metadata from filename
  ParseFileName = (name as text) as record =>
    let
        exportDate = Text.Start(name, 10),
        afterRelay = Text.AfterDelimiter(name, "Relay-"),
        noCsv = Text.BeforeDelimiter(afterRelay, ".csv"),
        noExport = if Text.EndsWith(noCsv, "Export") then Text.Start(noCsv, Text.Length(noCsv) - 6) else noCsv,
        // Server is the part after "Relay-" and before the next dash
        server = if Text.Contains(noCsv, "-") then Text.BeforeDelimiter(noCsv, "-") else noCsv,
        connector = Text.AfterDelimiter(noExport, "-", {0, RelativePosition.FromStart}),
        result = [ExportDate = exportDate, Server = server, Connector = connector]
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
  Renamed = Table.RenameColumns(Normalized, {{IPColumnName, "IP"}})
in
  Renamed
