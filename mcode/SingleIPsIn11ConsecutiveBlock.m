// =============================================
// File: SingleIPsIn11ConsecutiveBlock.m
// Purpose: Identifies single IPs that are part of a block of 11 or more consecutive addresses.
// Date: 2026-01-09
// Description:
//   - Loads files from local folder
//   - Parses and normalizes IP expressions
//   - Detects blocks of consecutive single IPs
//   - Flags IPs in blocks for consolidation
// =============================================

// POWER QUERY M: Single IPs in 11-Consecutive Block
let
    // --- Parameters ---
    LocalFolderPath = "C:\Development\IPLookup\exports",
    IPColumnName = "Expression",

    // --- Helpers ---
    IPv4ToInt = (ip as text) as number =>
        let parts = Text.Split(ip, "."), nums = List.Transform(parts, each Number.FromText(_)),
            value = (((nums{0} * 256 + nums{1}) * 256 + nums{2}) * 256 + nums{3})
        in value,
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
    CsvRows = Table.AddColumn(ExpandedMeta, "Rows", (parent) => let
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

    // --- Only True Single IPs ---
    OnlySingles = Table.SelectRows(Renamed, each [StartInt] = [EndInt] and not Text.Contains([IP], "-") and not Text.Contains([IP], "/")),

    // --- Find 11-Consecutive Blocks (using all StartInt values, including duplicates, for performance reasons) ---
    // Group by ExportDate, Server, Connector
    Grouped = Table.Group(OnlySingles, {"ExportDate", "Server", "Connector"}, {"Rows", each _, type table}),
    // For each group, find all StartInt values that are part of a sequence of 11+ consecutive numbers
    // NOTE: Not using List.Distinct for performance reasons; this may include duplicate IPs in block detection.
    MarkedGroups = Table.TransformColumns(
        Grouped,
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
    MarkedSingles = Table.Combine(MarkedGroups[Rows]),
    OnlyInBlock = Table.SelectRows(MarkedSingles, each [IsIn11ConsecutiveBlock] = true)
in
    OnlyInBlock
