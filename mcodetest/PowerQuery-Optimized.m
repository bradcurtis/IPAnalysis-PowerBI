// POWER BI OPTIMIZED VERSION
// Uses Table.NestedJoin and set operations instead of List.Accumulate

let
  // ========= PARAMETERS =========
  SharePointSiteUrl    = "https://fda.sharepoint.com/sites/ODT-EaaS-Team",
  FolderPathContains   = "/Shared Documents/Files Exported/Connector Export",

  // ========= HELPERS =========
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

  NormalizeCsvTable = (tbl as table, exportDate as text, server as text, connector as text, sourceName as text) as table =>
    let
      Promoted       = Table.PromoteHeaders(tbl, [PromoteAllScalars=true]),
      Typed          = Table.TransformColumnTypes(Promoted, {{"Expression", type text}}),
      WithLineNum    = Table.AddIndexColumn(Typed, "LineNumber", 2, 1, Int64.Type),
      WithParsed     = Table.AddColumn(WithLineNum, "Parsed", each try ParseExpression([Expression]) otherwise null),
      Filtered       = Table.SelectRows(WithParsed, each [Parsed] <> null),
      Expanded       = Table.ExpandRecordColumn(Filtered, "Parsed", {"StartInt", "EndInt"}, {"StartInt", "EndInt"}),
      WithMeta       = Table.AddColumn(
                        Table.AddColumn(
                          Table.AddColumn(
                            Table.AddColumn(Expanded, "ExportDate", each exportDate, type text),
                            "Server",   each server,   type text
                          ),
                          "Connector", each connector, type text
                        ),
                        "SourceFile", each sourceName, type text
                      ),
      Reordered      = Table.SelectColumns(WithMeta, {"Expression","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","LineNumber"})
    in
      Reordered,

  // ========= INGEST FROM SHAREPOINT =========
  Source     = SharePoint.Files(SharePointSiteUrl, [ApiVersion=15]),
  InFolder   = Table.SelectRows(Source, each Text.Contains([Folder Path], FolderPathContains, Comparer.OrdinalIgnoreCase)),
  NoAnon     = Table.SelectRows(InFolder, each not Text.Contains([Name], "Anonymous", Comparer.OrdinalIgnoreCase)),

  WithMeta   = Table.AddColumn(
                Table.AddColumn(
                  Table.AddColumn(
                    NoAnon,
                    "ParsedDate",   each ParseFileName([Name])[ExportDate],   type text
                  ),
                  "ParsedServer",   each ParseFileName([Name])[Server],   type text
                ),
                "ParsedConnector", each ParseFileName([Name])[Connector], type text
              ),

  CsvTables  = Table.AddColumn(
                WithMeta,
                "Csv",
                each Csv.Document([Content], [Delimiter=",", Encoding=65001, QuoteStyle=QuoteStyle.Csv])
              ),

  Normalized = Table.AddColumn(
                CsvTables,
                "Rows",
                each NormalizeCsvTable([Csv], [ParsedDate], [ParsedServer], [ParsedConnector], [Name])
              ),

  Combined   = Table.ExpandTableColumn(
                Table.SelectColumns(Normalized, {"Rows"}),
                "Rows",
                {"Expression","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","LineNumber"}
              ),

  // ========= GROUP BY DATE+SERVER =========
  Grouped = Table.Group(
    Combined,
    {"ExportDate", "Server"},
    {{"AllRows", each _, type table}}
  ),

  // ========= FIND OVERLAPS USING SET-BASED JOIN =========
  WithOverlaps = Table.AddColumn(
    Grouped,
    "OverlapResults",
    each
      let
        GroupTable = [AllRows],
        Sorted = Table.Sort(GroupTable, {{"StartInt", Order.Ascending}, {"EndInt", Order.Ascending}}),
        
        // Self-join: each row matched against all rows in the group
        SelfJoined = Table.NestedJoin(
          Sorted,
          {"ExportDate", "Server"},
          Sorted,
          {"ExportDate", "Server"},
          "Candidates",
          JoinKind.LeftOuter
        ),

        // Filter candidates: only rows that actually overlap
        WithFilteredCandidates = Table.AddColumn(
          SelfJoined,
          "MatchingCandidates",
          each
            let
              Left = _,
              Candidates = [Candidates],
              // Only keep rows where:
              // 1. Start <= left.End AND End >= left.Start (overlapping)
              // 2. Not the same source file (different connectors/lines)
              // 3. Not comparing to itself
              Filtered = Table.SelectRows(
                Candidates,
                (right) =>
                  right[StartInt] <= Left[EndInt] and
                  right[EndInt] >= Left[StartInt] and
                  right[SourceFile] <> Left[SourceFile] and
                  right[LineNumber] <> Left[LineNumber]
              )
            in
              Filtered
        ),

        // Expand candidates to create overlap records
        Expanded = Table.ExpandTableColumn(
          WithFilteredCandidates,
          "MatchingCandidates",
          {"Expression", "StartInt", "EndInt", "LineNumber", "SourceFile", "Connector"},
          {"RightExpression", "RightStartInt", "RightEndInt", "RightLineNumber", "RightSourceFile", "RightConnector"}
        ),

        // Remove rows with no matches (null values from left outer join)
        HasMatches = Table.SelectRows(Expanded, each [RightExpression] <> null),

        // Calculate overlap details and issue classification
        WithDetails = Table.AddColumn(
          HasMatches,
          "Details",
          each
            let
              OverlapStart = List.Max({[StartInt], [RightStartInt]}),
              OverlapEnd = List.Min({[EndInt], [RightEndInt]}),
              IsExact = [StartInt] = [RightStartInt] and [EndInt] = [RightEndInt],
              SameConnector = [Connector] = [RightConnector],
              
              IssueType = if IsExact and SameConnector then "ExactDuplicate-SameConnector"
                         else if IsExact then "ExactDuplicate-AcrossConnectors"
                         else if SameConnector then "PartialOverlap-SameConnector"
                         else "PartialOverlap-AcrossConnectors",
              
              OverlapDetail = 
                if IsExact then "ExactMatch"
                else if [StartInt] = [RightStartInt] and [EndInt] > [RightEndInt] then "SecondaryContainedInPrimary"
                else if [StartInt] = [RightStartInt] and [EndInt] < [RightEndInt] then "PrimaryContainedInSecondary"
                else if [StartInt] < [RightStartInt] and [EndInt] = [RightEndInt] then "SecondaryContainedInPrimary"
                else if [StartInt] > [RightStartInt] and [EndInt] = [RightEndInt] then "PrimaryContainedInSecondary"
                else if [StartInt] <= [RightStartInt] and [EndInt] >= [RightEndInt] then "SecondaryContainedInPrimary"
                else if [RightStartInt] <= [StartInt] and [RightEndInt] >= [EndInt] then "PrimaryContainedInSecondary"
                else "PartialOverlap",
              
              Result = [
                OverlapStartInt = OverlapStart,
                OverlapEndInt = OverlapEnd,
                IssueType = IssueType,
                OverlapDetail = OverlapDetail
              ]
            in
              Result
        ),

        // Expand the details record
        ExpandedDetails = Table.ExpandRecordColumn(
          WithDetails,
          "Details",
          {"OverlapStartInt", "OverlapEndInt", "IssueType", "OverlapDetail"},
          {"OverlapStartInt", "OverlapEndInt", "IssueType", "OverlapDetail"}
        ),

        // Remove duplicates (A overlaps B and B overlaps A - keep only one)
        Deduplicated = Table.Distinct(
          Table.SelectColumns(
            ExpandedDetails,
            {"ExportDate", "Server", "Connector", "Expression", "LineNumber", "SourceFile", "StartInt", "EndInt",
             "RightConnector", "RightExpression", "RightLineNumber", "RightSourceFile", "RightStartInt", "RightEndInt",
             "OverlapStartInt", "OverlapEndInt", "IssueType", "OverlapDetail"}
          )
        )
      in
        Deduplicated
  ),

  // ========= EXPAND AND FINALIZE =========
  ExpandedGroups = Table.ExpandTableColumn(
    WithOverlaps,
    "OverlapResults",
    {"Connector", "Expression", "LineNumber", "SourceFile", "StartInt", "EndInt",
     "RightConnector", "RightExpression", "RightLineNumber", "RightSourceFile", "RightStartInt", "RightEndInt",
     "OverlapStartInt", "OverlapEndInt", "IssueType", "OverlapDetail"}
  ),

  // Handle groups with no overlaps
  WithIssueCount = Table.AddColumn(
    WithOverlaps,
    "IssueCount",
    each Table.RowCount([OverlapResults])
  ),

  GroupsWithIssues = Table.SelectRows(WithIssueCount, each [IssueCount] > 0),
  GroupsWithoutIssues = Table.SelectRows(WithIssueCount, each [IssueCount] = 0),

  ResultsWithIssues = Table.ExpandTableColumn(
    GroupsWithIssues,
    "OverlapResults",
    {"Connector", "Expression", "LineNumber", "SourceFile", "StartInt", "EndInt",
     "RightConnector", "RightExpression", "RightLineNumber", "RightSourceFile", "RightStartInt", "RightEndInt",
     "OverlapStartInt", "OverlapEndInt", "IssueType", "OverlapDetail"}
  ),

  NoIssuesSummary = Table.AddColumn(
    Table.SelectColumns(GroupsWithoutIssues, {"ExportDate", "Server"}),
    "IssueType",
    each "NoIssuesFound",
    type text
  ),

  CombinedResults = Table.Combine({
    Table.SelectColumns(ResultsWithIssues, {
      "ExportDate", "Server", "IssueType", "OverlapDetail",
      "Connector", "Expression", "LineNumber", "SourceFile", "StartInt", "EndInt",
      "RightConnector", "RightExpression", "RightLineNumber", "RightSourceFile", "RightStartInt", "RightEndInt",
      "OverlapStartInt", "OverlapEndInt"
    }),
    NoIssuesSummary
  }),

  Sorted = Table.Sort(
    CombinedResults,
    {
      {"ExportDate", Order.Descending},
      {"Server", Order.Ascending},
      {"IssueType", Order.Ascending},
      {"LineNumber", Order.Ascending}
    }
  )
in
  Sorted
